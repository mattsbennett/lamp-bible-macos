import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// Telling what the writer changed in Slide Studio from what Lamp changed
/// itself.
///
/// The point of all this is a warning an agent can act on before it
/// regenerates `presentation.lampdeck` and throws the writer's editing away.
/// A warning that fires when nothing happened is worse than none, because it
/// is the one an agent learns to skip — so most of what is held here is about
/// staying quiet.
struct PresentationStudioEditsTests {
    private func makeWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-studio-edits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func deck() -> LampPresentationDeck {
        var deck = LampPresentationDeck.starter(title: "Psalm 23")
        deck.slides = (1...3).map { index in
            LampPresentationSlide(
                id: "slide-\(index)",
                layout: .titleAndBody,
                blocks: [
                    .init(kind: .title, text: "Heading \(index)"),
                    .init(kind: .body, text: "Body \(index)"),
                ],
                speakerNotes: "Notes \(index)"
            )
        }
        return deck
    }

    private func compare(
        _ change: (inout LampPresentationDeck) -> Void
    ) -> LampPresentationImportStatus.StudioEdits {
        let written = deck()
        var library = written
        change(&library)
        return LampPresentationStudioEdits.compare(library: library, against: written)
    }

    @Test func anuntouchedDeckReportsNothing() {
        #expect(compare { _ in }.isEmpty)
    }

    @Test func aneditedSlideIsNamed() {
        let edits = compare { $0.slides[1].blocks[1].text = "Rewritten by hand" }

        #expect(edits.changedSlideIDs == ["slide-2"])
        #expect(edits.addedSlideIDs.isEmpty)
        #expect(edits.removedSlideIDs.isEmpty)
        #expect(edits.isEmpty == false)
    }

    @Test func anaddedSlideIsNamedAsAddedRatherThanChanged() {
        let edits = compare {
            $0.slides.append(
                LampPresentationSlide(id: "slide-4", layout: .blank, blocks: [])
            )
        }

        #expect(edits.addedSlideIDs == ["slide-4"])
        #expect(edits.changedSlideIDs.isEmpty)
    }

    @Test func adeletedSlideIsNamed() {
        let edits = compare { $0.slides.removeFirst() }

        #expect(edits.removedSlideIDs == ["slide-1"])
        #expect(edits.changedSlideIDs.isEmpty)
    }

    /// Reordering is an edit an agent would silently undo, and nothing about
    /// the slides themselves shows it.
    @Test func reorderingTheSlidesIsReportedThoughNoSlideChanged() {
        let edits = compare { $0.slides.reverse() }

        #expect(edits.reordered)
        #expect(edits.changedSlideIDs.isEmpty)
        #expect(edits.addedSlideIDs.isEmpty)
        #expect(edits.removedSlideIDs.isEmpty)
    }

    @Test func thedecksOwnSettingsAreReportedApartFromItsSlides() {
        #expect(compare { $0.theme.accentColor = "#FF0000" }.deckSettingsChanged)
        #expect(compare { $0.title = "A New Title" }.deckSettingsChanged)
        #expect(compare { $0.aspectRatio = .standard }.deckSettingsChanged)
        #expect(compare { $0.slides[0].blocks[0].text = "x" }.deckSettingsChanged == false)
    }

    // MARK: - What Lamp does itself

    /// The case the whole design turns on. Lamp re-derives a manuscript deck's
    /// notes and saves it again every time the writing is saved, so comparing
    /// the notes would report Lamp's own work as the writer's — on every prose
    /// edit, for ever.
    @Test func notesLampDerivesFromTheWritingAreNotTheWritersEdits() {
        var written = deck()
        written.speakerNotesSource = .manuscript
        var library = written
        library.slides[0].speakerNotes = "Re-split from the writing just now"
        library.slides[2].speakerNotes = ""

        let edits = LampPresentationStudioEdits.compare(library: library, against: written)

        #expect(edits.isEmpty, "a deck whose notes follow the writing is not edited by a re-split")
    }

    /// The other half: where the notes are the author's, editing them counts.
    @Test func notesTypedOnADeckThatDoesNotFollowTheWritingAreTheWritersEdits() {
        var written = deck()
        written.speakerNotesSource = .authored
        var library = written
        library.slides[0].speakerNotes = "Typed into the editor"

        let edits = LampPresentationStudioEdits.compare(library: library, against: written)

        #expect(edits.changedSlideIDs == ["slide-1"])
    }

    /// Notes are the only thing excused. A manuscript deck edited anywhere
    /// else is still reported.
    @Test func amanuscriptDecksOtherEditsAreStillReported() {
        var written = deck()
        written.speakerNotesSource = .manuscript
        var library = written
        library.slides[1].speakerNotes = "re-split"
        library.slides[1].blocks[0].text = "Edited by hand"

        let edits = LampPresentationStudioEdits.compare(library: library, against: written)

        #expect(edits.changedSlideIDs == ["slide-2"])
    }

    // MARK: - Against the workspace and the library

    @Test func whatLampWroteIsReadBackAsItWentIn() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let written = deck()

        LampPresentationStudioEdits.recordWritten(written, in: workspace)

        #expect(LampPresentationStudioEdits.lastWritten(in: workspace) == written)
    }

    /// The marker belongs with Lamp's other bookkeeping, not beside the
    /// artifact where an agent would find it and take it for one of its own.
    @Test func themarkerIsKeptOutOfTheAgentsWayInDotLamp() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let url = LampPresentationStudioEdits.markerURL(in: workspace)

        #expect(url.deletingLastPathComponent().lastPathComponent == ".lamp")
    }

    @Test func aworkspaceWithNoImportYetComparesToNothing() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let library = workspace.appendingPathComponent("library", isDirectory: true)
        let store = LampPresentationDeckStore(rootURL: library)
        try store.save(deck())

        #expect(
            LampPresentationStudioEdits.edits(
                in: workspace, deckID: deck().id, store: store
            ) == nil,
            "nothing has been imported, so there is nothing the writer could have changed since"
        )
    }

    @Test func adeckNoLongerInTheLibraryComparesToNothing() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(
            rootURL: workspace.appendingPathComponent("library", isDirectory: true)
        )
        LampPresentationStudioEdits.recordWritten(deck(), in: workspace)

        #expect(
            LampPresentationStudioEdits.edits(
                in: workspace, deckID: deck().id, store: store
            ) == nil
        )
    }

    @Test func aneditInTheLibraryIsFoundThroughTheStore() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(
            rootURL: workspace.appendingPathComponent("library", isDirectory: true)
        )
        let written = deck()
        LampPresentationStudioEdits.recordWritten(written, in: workspace)
        var edited = written
        edited.slides[0].blocks[0].text = "Edited in Slide Studio"
        try store.save(edited)

        let edits = try #require(
            LampPresentationStudioEdits.edits(in: workspace, deckID: written.id, store: store)
        )

        #expect(edits.changedSlideIDs == ["slide-1"])
        #expect(edits.changedAt != nil, "the status says when the library's copy was written")
    }

    /// Unlike the import summary and the notes summary, this one is not
    /// carried forward when a later check does not supply it.
    ///
    /// Those two describe things that happened and stay true. This describes
    /// how two copies stand *now*, and a stale copy of that is the exact bug
    /// it exists to prevent: an agent told the writer has edits long after an
    /// import took them, or told nothing while they sit there.
    @Test func thewarningIsNeverCarriedForwardIntoACheckThatDidNotFindIt() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        LampPresentationImportStatusStore.write(
            LampPresentationImportStatus(
                outcome: .unchanged,
                message: "No change since the last import.",
                deckID: "deck-1",
                studioEdits: .init(changedSlideIDs: ["slide-1"])
            ),
            in: workspace
        )

        LampPresentationImportStatusStore.writeIfChanged(
            LampPresentationImportStatus(
                outcome: .imported, message: "Imported.", deckID: "deck-1"
            ),
            in: workspace
        )

        let stored = try #require(LampPresentationImportStatusStore.read(in: workspace))
        #expect(stored.studioEdits == nil, "the import took those edits; the warning must go")
        #expect(stored.lastImport != nil, "the import summary is still carried as before")
    }

    // MARK: - What the store will hold

    /// Slide Studio writes the deck as it stands, valid or not, because every
    /// error the validator raises is a state someone passes through while
    /// editing: a title cleared to retype it, every slide deleted to start
    /// again. Refusing to store those lost everything typed since the deck last
    /// validated, as soon as the window closed.
    ///
    /// This is the contract that makes writing them safe. Validity gates
    /// publishing — presenting, the agent's preview, import — not remembering.
    @Test func adeckTheValidatorRejectsIsStillRememberedByTheStore() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(
            rootURL: workspace.appendingPathComponent("library", isDirectory: true)
        )
        var halfEdited = deck()
        halfEdited.title = ""
        halfEdited.theme.backgroundColor = "#12"

        #expect(
            LampPresentationDeckValidator.errors(in: halfEdited).isEmpty == false,
            "a cleared title and a half-typed colour are errors, which is the point"
        )

        #expect(throws: LampPresentationDeckStoreError.self) {
            try store.save(halfEdited)
        }

        let support = workspace.appendingPathComponent("support", isDirectory: true)
        try LampSlideStudioDrafts.write(halfEdited, inApplicationSupport: support)

        #expect(
            LampSlideStudioDrafts.read(forDeck: halfEdited.id, inApplicationSupport: support)
                == halfEdited,
            "what was typed comes back, errors and all"
        )
    }

    /// Sync, or another window, put another version in the library while this
    /// one was being edited.
    @Test func aVersionThatCameDownWhileEditingIsKept() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        let opened = deck()
        var theirs = opened, mine = opened
        theirs.title = "From the other Mac"
        mine.title = "Typed here"
        try store.save(theirs)
        let name = store.deckFileURL(for: opened.id).lastPathComponent + ".kept"
        var base: LampPresentationDeck? = opened
        #expect(try LampSlideStudioSaving.save(mine, madeFrom: &base, in: store, inApplicationSupport: support)
            == .stored(mine, notice: "“Typed here” was changed outside this window before your changes were saved. "
                + "Yours are saved now. The other version was kept beside it, as “\(name)”."))
        let kept = store.decksDirectoryURL.appendingPathComponent(name)
        #expect(try LampPresentationDeckStore.decode(Data(contentsOf: kept)) == theirs)
        #expect(try store.deck(id: opened.id) == mine)
        // Said once: the next save was made from this one.
        var more = mine
        more.title = "Typed more"
        #expect(try LampSlideStudioSaving.save(more, madeFrom: &base, in: store, inApplicationSupport: support)
            == .stored(more, notice: nil))
        #expect(base == more)
    }

    /// The draft remembers what it was made from, so the version that came
    /// down between the two is not taken for it.
    @Test func aDraftOpenedAgainKeepsWhatCameDownMeanwhile() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        let opened = deck()
        try store.save(opened)
        var mine = opened
        mine.title = ""
        var base: LampPresentationDeck? = opened
        #expect(try LampSlideStudioSaving.save(mine, madeFrom: &base, in: store, inApplicationSupport: support) == .unfinished)
        #expect(base == opened)
        #expect(try store.deck(id: opened.id) == opened)
        var theirs = opened
        theirs.title = "From the other Mac"
        try store.save(theirs)

        let draft = try #require(LampSlideStudioDrafts.kept(forDeck: opened.id, inApplicationSupport: support))
        #expect(draft.deck == mine && draft.madeFrom == opened)
        #expect(LampSlideStudioSaving.status(openingWith: draft.deck) == "Unfinished — fix the errors to save")
        var finished = draft.deck
        finished.title = "Finished"
        base = draft.madeFrom
        guard case .stored(finished, let notice) = try LampSlideStudioSaving.save(
            finished, madeFrom: &base, in: store, inApplicationSupport: support
        ) else { Issue.record("not stored"); return }
        #expect(notice != nil)
        let kept = store.deckFileURL(for: opened.id).appendingPathExtension("kept")
        #expect(try LampPresentationDeckStore.decode(Data(contentsOf: kept)) == theirs)
        #expect(LampSlideStudioDrafts.read(forDeck: opened.id, inApplicationSupport: support) == nil)
    }

    /// With nowhere to keep the other version, neither it nor the work goes.
    @Test func workThatCannotBeSavedIsHeldAsADraft() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let library = workspace.appendingPathComponent("library", isDirectory: true)
        let store = LampPresentationDeckStore(rootURL: library)
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        let opened = deck()
        var theirs = opened, mine = opened
        theirs.title = "From the other Mac"
        mine.title = "Typed here"
        try store.save(theirs)
        // Where a version is staged is no folder.
        try Data().write(to: library.appendingPathComponent(".lamp-sync-staging"))
        var base: LampPresentationDeck? = opened
        guard case .notSavedOver(let message) = try LampSlideStudioSaving.save(
            mine, madeFrom: &base, in: store, inApplicationSupport: support
        ) else { Issue.record("saved over it"); return }
        #expect(message.hasPrefix("“Typed here” wasn’t saved. Your library has another version of it"))
        #expect(message.hasSuffix(" Your changes are kept as a draft on this Mac."))
        #expect(try store.deck(id: opened.id) == theirs)
        #expect(LampSlideStudioDrafts.kept(forDeck: opened.id, inApplicationSupport: support)?.deck == mine)
        #expect(LampSlideStudioDrafts.kept(forDeck: opened.id, inApplicationSupport: support)?.madeFrom == opened)
        #expect(base == opened)
        // Opened again, it has no errors to fix.
        let draft = LampSlideStudioDrafts.read(forDeck: opened.id, inApplicationSupport: support)
        #expect(LampSlideStudioSaving.status(openingWith: draft) == "Not saved — kept as a draft")
        #expect(LampSlideStudioSaving.status(openingWith: nil) == "Saved")
        // Nor for a block whose words were cleared, which a save leaves out.
        mine.slides[0].blocks[1].text = ""
        #expect(LampSlideStudioSaving.status(openingWith: mine) == "Not saved — kept as a draft")
    }

    /// From the analysis of a word, to a deck that is open in no window.
    @Test func aSlideAddedFromOutsideKeepsAVersionSavedMeanwhile() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let read = deck()
        var added = read, theirs = read
        added.slides.append(LampPresentationSlide(id: "slide-4", layout: .blank, blocks: []))
        theirs.slides[0].blocks[0].text = "From the other Mac"
        #expect(try LampSlideStudioSaving.saveAddedSlide(in: read, madeFrom: nil, to: store) == nil)
        #expect(try LampSlideStudioSaving.saveAddedSlide(in: added, madeFrom: read, to: store) == nil)
        try store.save(theirs)
        let name = store.deckFileURL(for: read.id).lastPathComponent + ".kept"
        #expect(try LampSlideStudioSaving.saveAddedSlide(in: added, madeFrom: read, to: store)
            == "“Psalm 23” was changed while a slide was being added to it. The one with the new slide is in your library. "
                + "The other version was kept beside it, as “\(name)”.")
        #expect(try store.deck(id: read.id) == added)
        #expect(try LampPresentationDeckStore.decode(Data(
            contentsOf: store.decksDirectoryURL.appendingPathComponent(name))) == theirs)
    }

    /// The window has no save of its own beside that one, and no deletion but
    /// the one that is recorded.
    @Test func studioSavesNoOtherWay() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMac")
        func source(_ path: String) throws -> [Substring] {
            try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8).split(separator: "\n")
        }
        let lines = try source("Presentation/SlideStudioView.swift")
        #expect(!lines.contains { $0.contains("store.save(") || $0.contains("store.delete(") || $0.contains("recordDeletion(") })
        #expect(lines.contains { $0.contains("guard try store.deleteEverywhere(id: deck.id) else {") })
        #expect(lines.contains { $0.contains("LampSlideStudioDrafts.discard(forDeck: fromDraftOf ?? deck.id,") })
        // Once stored, its later drafts are its own.
        #expect(lines.contains("            fromDraftOf = nil"))
        #expect(lines.contains { $0.contains("deck, madeFrom: &madeFrom, fromDraftOf: fromDraftOf, in: store,") })
        #expect(lines.contains { $0.contains("madeFrom = draft.map(\\.madeFrom) ?? selected") })
        #expect(lines.contains { $0.contains("madeFrom = diskDeck") })
        #expect(lines.contains { $0.contains("LampSlideStudioSaving.status(openingWith: draft?.deck)") })
        let analysis = try source("Library/StrongsAnalysisView.swift")
        #expect(!analysis.contains { $0.contains("store.save(") })
        #expect(analysis.contains { $0.contains("(deck, read) = (stored, stored)") })
        #expect(analysis.contains { $0.contains("saveAddedSlide(in: deck, madeFrom: read, to: store)") })
    }

    @Test func aDeckOpenedFromAFileKeepsTheLibrarysVersion() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let held = deck()
        var opened = held
        opened.title = "An old export"
        try store.save(held)
        #expect(try LampSlideStudioSaving.bringIn(held, to: store) == nil)
        let name = store.deckFileURL(for: held.id).lastPathComponent + ".kept"
        #expect(try LampSlideStudioSaving.bringIn(opened, to: store)
            == "“An old export” was already in your library in another version. The one you opened took its place. "
                + "The other version was kept beside it, as “\(name)”.")
        #expect(try store.deck(id: held.id) == opened)
    }

    /// The copy is another deck, in a file of its own beside the one that has
    /// the name, and importing the file again updates it.
    @Test func aCopyTakesTheSameIDEachTime() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        var held = deck(), opened = deck()
        (held.id, held.title, opened.id, opened.title) = ("a_b", "Good Friday", "a/b", "Easter Talk")
        try store.save(held)
        let error = #expect(throws: LampPresentationDeckStoreError.self) { try LampSlideStudioSaving.bringIn(opened, to: store) }
        let refused = try #require(error.flatMap { LampRefusedDeckImport(opened, $0) })
        #expect(refused.deck == opened)
        #expect(refused.message == "“Easter Talk” wasn’t saved. Lamp would keep it in the same file as “Good Friday”, which was "
            + "left as it is. You can import it as a copy, in a file of its own. Importing it as a copy again updates that copy.")
        #expect(LampRefusedDeckImport(opened, CocoaError(.fileWriteOutOfSpace)) == nil)

        let copy = LampSlideStudioSaving.copy(of: opened)
        #expect(try LampSlideStudioSaving.bringIn(copy, to: store) == nil)
        #expect(copy.title == "Easter Talk" && copy.slides == opened.slides)
        opened.title = "Easter Talk, again"
        let again = LampSlideStudioSaving.copy(of: opened)
        #expect(again.id == copy.id && copy.id != opened.id)
        // As any version already here, the first is kept beside it.
        #expect(try LampSlideStudioSaving.bringIn(again, to: store)?.contains("“\(copy.id).lampdeck.kept”") == true)
        #expect(Set(try store.decks().map(\.title)) == ["Good Friday", "Easter Talk, again"])
        #expect(LampSlideStudioSaving.copy(of: held).id != copy.id)
    }

    /// Two IDs one file name is made from: neither deck opens in, replaces or
    /// forgets the other's draft.
    @Test func aDraftBelongsToItsDeck() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        func title(_ id: String) -> String? { LampSlideStudioDrafts.read(forDeck: id, inApplicationSupport: support)?.title }
        func write(_ id: String, _ title: String) throws {
            var draft = deck()
            (draft.id, draft.title) = (id, title)
            try LampSlideStudioDrafts.write(draft, inApplicationSupport: support)
        }
        try write("a/b", "Easter")
        #expect(title("a_b") == nil)
        try write("a_b", "Good Friday")
        #expect(title("a/b") == "Easter" && title("a_b") == "Good Friday")
        try write("a_b", "Good Friday 2")
        try write("a/b", "Easter 2")
        #expect(title("a/b") == "Easter 2" && title("a_b") == "Good Friday 2")
        LampSlideStudioDrafts.discard(forDeck: "a_b", inApplicationSupport: support)
        #expect(title("a/b") == "Easter 2" && title("a_b") == nil)
        try write("a_b", "Good Friday 2")
        LampSlideStudioDrafts.discard(forDeck: "a/b", inApplicationSupport: support)
        #expect(title("a/b") == nil && title("a_b") == "Good Friday 2")
        try write("a_b", "Good Friday 3")
        #expect(title("a_b") == "Good Friday 3")
        LampSlideStudioDrafts.discard(forDeck: "a_b", inApplicationSupport: support)
        #expect(title("a_b") == nil)
    }

    /// Once the deck is storable again the draft goes, or reopening would hand
    /// back the broken version of a deck that has since been fixed.
    @Test func thedraftIsForgottenOnceTheDeckIsStorable() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        var halfEdited = deck()
        halfEdited.title = ""
        try LampSlideStudioDrafts.write(halfEdited, inApplicationSupport: support)

        LampSlideStudioDrafts.discard(forDeck: halfEdited.id, inApplicationSupport: support)

        #expect(
            LampSlideStudioDrafts.read(forDeck: halfEdited.id, inApplicationSupport: support) == nil
        )
    }

    /// A draft is a recovery copy. One that will not decode must not stop the
    /// stored deck opening — that would turn a lost edit into a lost deck.
    @Test func anunreadableDraftIsTreatedAsNoDraft() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let support = workspace.appendingPathComponent("support", isDirectory: true)
        let url = LampSlideStudioDrafts.url(forDeck: "deck-1", inApplicationSupport: support)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("not a deck".utf8).write(to: url)

        #expect(
            LampSlideStudioDrafts.read(forDeck: "deck-1", inApplicationSupport: support) == nil
        )
    }

    /// The gate that keeps the poll cheap has to actually notice a save.
    @Test func thestampMovesWhenTheLibrarysCopyIsSavedAgain() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(
            rootURL: workspace.appendingPathComponent("library", isDirectory: true)
        )
        var written = deck()
        try store.save(written)
        let before = try #require(
            LampPresentationStudioEdits.stamp(deckID: written.id, store: store)
        )

        written.slides[0].blocks[1].text = String(repeating: "Longer now. ", count: 20)
        try store.save(written)

        #expect(LampPresentationStudioEdits.stamp(deckID: written.id, store: store) != before)
    }
}
