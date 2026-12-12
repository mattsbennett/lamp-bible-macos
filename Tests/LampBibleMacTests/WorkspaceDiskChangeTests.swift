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
        #expect(look.adopted.first?.text.utf8.elementsEqual("e\u{301}".utf8) == true)
        let revision = try #require(try await f.history().first)
        #expect(revision.beforeMarkdown.utf8.elementsEqual("é".utf8))
        #expect(revision.afterMarkdown.utf8.elementsEqual("e\u{301}".utf8))
        _ = try await f.marks()
    }
}
