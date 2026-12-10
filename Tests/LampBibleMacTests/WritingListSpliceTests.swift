import Combine
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// `Documentation/decisions/0004` in lamp-bible-core: a save puts one writing
/// in its place in the list rather than reading every writing again.
///
/// The risk that buys is a list this app maintains by hand drifting from the
/// one the library would give it. So each of these saves something and then
/// asks the library for the whole list, and the two must agree — in contents
/// and in order.
@MainActor
struct WritingListSpliceTests {
    /// `ai` turns the AI features on, which the take-in of a requested
    /// writing is gated behind: without it that path returns before it does
    /// anything, and a test of it would pass for the wrong reason.
    private func model(ai: Bool = false) throws -> (model: LibraryModel, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-splice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let defaults = UserDefaults(suiteName: "lamp.splice.\(UUID().uuidString)")!
        if ai { defaults.set(true, forKey: LampPreferenceDefaults.aiFeaturesKey) }
        return (LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil), root)
    }

    /// A model publishes the helper's descriptor only where it is told to.
    /// Every model here is told nowhere: given the real place, each test run
    /// withdrew the reader's own descriptor, pointing it at a throwaway
    /// library with outside apps turned off.
    @Test func aModelWithdrawsOnlyTheDescriptorItIsGiven() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-support-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try LampAgentDescriptorStore.write(
            LampAgentDescriptor(libraryRootPath: "/elsewhere", policyPath: "/elsewhere/p.json", allowsExternalApps: true),
            inApplicationSupport: support
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-splice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "lamp.splice.\(UUID().uuidString)")!
        _ = LibraryModel(
            library: LampLibrary(rootURL: root.appendingPathComponent("Library")),
            defaults: defaults, agentApplicationSupportURL: support
        )
        #expect(try LampAgentDescriptorStore.read(inApplicationSupport: support).allowsExternalApps == false)
    }

    private func writing(
        _ id: String, title: String, series: String? = nil, order: Int? = nil, date: String? = nil
    ) -> LampDevotional {
        LampDevotional(
            id: id,
            moduleID: LampPersonalModule.writing.id,
            moduleName: LampPersonalModule.writing.name,
            title: title,
            date: date,
            seriesName: series,
            seriesOrder: order,
            content: "The body of \(title).",
            isEditable: true
        )
    }

    private func matchesTheLibrary(_ model: LibraryModel) async throws -> Bool {
        let listed = try await model.library.devotionals()
        return model.devotionals.map(\.id) == listed.map(\.id)
    }

    @Test func aSavedWritingLandsWhereTheLibraryWouldPutIt() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }

        for (id, title) in [("c", "Candle"), ("a", "Altar"), ("b", "Bread")] {
            _ = try await model.savePersonalDevotional(writing(id, title: title))
            #expect(try await matchesTheLibrary(model))
        }
        #expect(model.devotionals.map(\.title) == ["Altar", "Bread", "Candle"])
    }

    /// A title, a date or a series decides where the library puts a writing,
    /// so an edit can move it. The row cannot simply be replaced in place.
    @Test func anEditThatMovesAWritingMovesItInTheList() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        for (id, title) in [("a", "Altar"), ("b", "Bread"), ("c", "Candle")] {
            _ = try await model.savePersonalDevotional(writing(id, title: title))
        }

        _ = try await model.savePersonalDevotional(writing("a", title: "Zeal"))

        #expect(model.devotionals.map(\.title) == ["Bread", "Candle", "Zeal"])
        #expect(try await matchesTheLibrary(model))
    }

    @Test func aSeriesAndADateOrderTheSameWayTheLibraryDoes() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try await model.savePersonalDevotional(
            writing("plain", title: "Standalone", date: "2026-02-01")
        )
        _ = try await model.savePersonalDevotional(
            writing("s2", title: "Second", series: "Advent", order: 2)
        )
        _ = try await model.savePersonalDevotional(
            writing("s1", title: "First", series: "Advent", order: 1)
        )
        _ = try await model.savePersonalDevotional(
            writing("early", title: "Earlier", date: "2026-01-01")
        )

        #expect(try await matchesTheLibrary(model))
        #expect(model.devotionals.map(\.id) == ["early", "plain", "s1", "s2"])
    }

    /// A writing that already exists is not started again — and the check
    /// cannot be made against the list in memory, because the list is filled
    /// after launch rather than during it. Before this was asked of the
    /// library, a pending request naming an existing writing overwrote its
    /// title and body with the ones the request carried.
    @Test func aPendingStartDoesNotOverwriteAWritingThatExists() async throws {
        let (model, root) = try model(ai: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        // Written straight to the library, so the model's list is empty —
        // which is what a launch looks like now.
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: "already-here",
            moduleID: LampPersonalModule.writing.id,
            moduleName: LampPersonalModule.writing.name,
            title: "What the writer called it",
            content: "The body the writer wrote.",
            isEditable: true
        ))
        #expect(model.devotionals.isEmpty)

        try LampWritingStarts.write(
            LampWritingStarts.Start(
                id: "already-here",
                title: "What the request called it",
                draft: "The draft the request carried."
            ),
            inApplicationSupport: support
        )

        await model.takeInRequestedWritings(applicationSupportURL: support)

        let held = try await model.library.personalDevotional(id: "already-here")
        #expect(held?.title == "What the writer called it")
        #expect(held?.content == "The body the writer wrote.")
        // And the request is forgotten rather than tried again next launch.
        #expect(LampWritingStarts.pending(inApplicationSupport: support).isEmpty)
    }

    /// A saved writing's row summary is worked out before the list shows
    /// it, away from the main thread: the rows drawn as the list changed
    /// worked it out there otherwise, about 35 ms for a long writing, just
    /// as the writer took up typing again.
    @Test func aSavedWritingsRowSummaryIsReadyBeforeItIsListed() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString

        _ = try await model.savePersonalDevotional(writing(id, title: "Lamp"))

        let listed = try #require(model.devotionals.first { $0.id == id })
        #expect(WritingRowSummaries.shared.holds(listed))
        #expect(WritingRowSummaries.shared.snippet(for: listed) == "The body of Lamp.")
    }

    @Test func aDeletedWritingLeavesTheList() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        for (id, title) in [("a", "Altar"), ("b", "Bread")] {
            _ = try await model.savePersonalDevotional(writing(id, title: title))
        }

        try await model.deletePersonalDevotional(id: "a")

        #expect(model.devotionals.map(\.id) == ["b"])
        #expect(try await matchesTheLibrary(model))
    }

    /// Writings tied on everything the order looks at — two called
    /// "Untitled", which auto-titled drafts are — still land where the
    /// library would put them. The order ends at the id for that reason.
    @Test func writingsTiedOnEverythingKeepTheLibrarysOrder() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }

        for id in ["b", "a", "c"] {
            _ = try await model.savePersonalDevotional(writing(id, title: "Untitled"))
            #expect(try await matchesTheLibrary(model))
        }
        #expect(model.devotionals.map(\.id) == ["a", "b", "c"])
    }

    /// A writing whose stored copy is dated ahead of this Mac — synced from a
    /// device whose clock runs fast — still has its edit shown. The first
    /// version of the splice compared the two dates and kept the old body.
    @Test func anEditOfAFutureDatedWritingIsShown() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let ahead = Date().addingTimeInterval(60 * 60 * 24)
        _ = try await model.library.savePersonalDevotional(
            LampDevotional(
                id: "a",
                moduleID: LampPersonalModule.writing.id,
                moduleName: LampPersonalModule.writing.name,
                title: "Altar",
                content: "The copy from the other device.",
                lastModified: ahead,
                isEditable: true
            ),
            preserveLastModified: true
        )
        await model.refreshNow()
        #expect(model.devotionals.first?.content == "The copy from the other device.")

        _ = try await model.savePersonalDevotional(
            writing("a", title: "Altar"), reviewTexts: []
        )

        #expect(model.devotionals.first?.content == "The body of Altar.")
        #expect(try await matchesTheLibrary(model))
    }

    /// A save of the same writing twice in the same second: the stored copy
    /// keeps whole seconds while the copy just saved still has its fractions,
    /// so a comparison that was not to the second dropped the newer body.
    @Test func twoSavesInOneSecondKeepTheLaterBody() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.savePersonalDevotional(writing("a", title: "Altar"))

        var edited = writing("a", title: "Altar")
        edited = LampDevotional(
            id: "a",
            moduleID: edited.moduleID,
            moduleName: edited.moduleName,
            title: "Altar",
            content: "A second body, saved in the same second.",
            isEditable: true
        )
        _ = try await model.savePersonalDevotional(edited)

        #expect(model.devotionals.first?.content == "A second body, saved in the same second.")
        #expect(try await matchesTheLibrary(model))
    }

    /// An editor's hold on a stored writing, as an editor takes one when it
    /// opens. Ids here are fresh: the holds are the app's, not the test's.
    private func hold(_ saved: LampDevotional) throws -> (WritingHold, Date) {
        let revision = try #require(saved.lastModified)
        return (WritingChatTurns.hold(saved.id, revision: revision, digest: nil), revision)
    }

    private func freshID() -> String { "held-\(UUID().uuidString)" }

    /// Deleted here, an editor's save of it writes nothing, and the deletion
    /// stands for sync to carry.
    @Test func aSaveAfterADeleteHereWritesNothing() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        defer { held.release() }

        try await model.deletePersonalDevotional(id: id)
        #expect(held.localDelete == .done)
        let outcome = try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held)

        #expect(outcome == .deletedHere)
        #expect(try await model.library.personalDevotional(id: id) == nil)
        #expect(model.devotionals.isEmpty)
        let entry = try #require(try await model.library.personalDeletionLedger().entry(.devotional, id))
        #expect(entry.isDeleted(itemModified: nil))
    }

    /// Deleted on another device — by sync, behind the model — an editor's
    /// save puts it back under its own id, and says so.
    @Test func aSaveAfterADeletionElsewherePutsTheWritingBack() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        defer { held.release() }

        try await model.library.deletePersonalDevotional(id: id)
        let outcome = try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held)

        guard case .saved(let saved, putBack: true) = outcome else { Issue.record("not put back: \(outcome)"); return }
        #expect(saved.title == "Altar, edited")
        #expect(try await model.library.personalDevotional(id: id)?.title == "Altar, edited")
        #expect(model.devotionals.map(\.title) == ["Altar, edited"])
        #expect(model.startedWritingMessage?.contains("brought it back") == true)
        // Present since the deletion, so sync carries the writing, not the
        // deletion.
        let entry = try #require(try await model.library.personalDeletionLedger().entry(.devotional, id))
        #expect(!entry.isDeleted(itemModified: nil))
    }

    /// Deleted here and put back, then deleted by sync: an editor that
    /// opened on the copy put back puts it back again, while the editor the
    /// Delete was made against still writes nothing. A mark per hold, not
    /// per writing, so a Delete here never stands for a later deletion.
    @Test func aDeleteHereStandsOnlyForTheHoldsItWasMadeAgainst() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let older = try await model.savePersonalDevotional(writing(id, title: "Altar"))
        let (first, firstRevision) = try hold(older)
        defer { first.release() }
        try await model.deletePersonalDevotional(id: id)
        _ = try await model.library.savePersonalDevotional(older, preserveLastModified: true)
        await model.refreshNow()
        let (second, secondRevision) = try hold(try #require(model.devotionals.first))
        defer { second.release() }

        try await model.library.deletePersonalDevotional(id: id)

        #expect(second.localDelete == .notAsked)
        guard case .saved(_, putBack: true) = try await model.saveHeldWriting(
            writing(id, title: "Altar, again"), heldAt: secondRevision, hold: second
        ) else { Issue.record("not put back"); return }
        #expect(try await model.saveHeldWriting(
            writing(id, title: "Altar, from the first"), heldAt: firstRevision, hold: first
        ) == .deletedHere)
        #expect(try await model.library.personalDevotional(id: id)?.title == "Altar, again")
    }

    /// A deletion elsewhere followed by a newer copy coming in: the save
    /// writes nothing over it.
    @Test func aSaveNeverWritesOverANewerCopyPutBackMeanwhile() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let saved = try await model.savePersonalDevotional(writing(id, title: "Altar"))
        let (held, revision) = try hold(saved)
        defer { held.release() }
        try await model.library.deletePersonalDevotional(id: id)
        let newer = LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
            title: "Altar, from the phone", content: "Its body.", created: saved.created,
            lastModified: revision.addingTimeInterval(120), isEditable: true
        )
        _ = try await model.library.savePersonalDevotional(newer, preserveLastModified: true)

        #expect(try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held) == .newer)
        #expect(try await model.library.personalDevotional(id: id)?.title == "Altar, from the phone")
    }

    /// A Delete being made here: a save it refuses waits for its answer,
    /// and, the Delete made, is not put back; failed, it is.
    @Test func aSaveRefusedByADeleteBeingMadeHereFollowsItsAnswer() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        for deleteLands in [true, false] {
            let id = freshID()
            let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
            defer { held.release() }
            let marked = WritingChatTurns.beginDelete(of: id)
            try await model.library.deletePersonalDevotional(id: id)

            // Answered only once the save is known to wait on it; a save that
            // never waits ends the wait for the answer too, and is caught.
            let signal = WaitSignal()
            model.heldSaveWaitsOnADeleteHere = { signal.waited = true; signal.fire() }
            var saving: Task<LibraryModel.HeldWritingSave, Error>!
            await withCheckedContinuation { continuation in
                signal.continuation = continuation
                saving = Task {
                    defer { signal.fire() }
                    return try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held)
                }
            }
            let waited = signal.waited
            #expect(waited, "the save did not wait on the Delete")
            WritingChatTurns.endDelete(marked, of: id, deleted: deleteLands)
            let outcome = try await saving.value

            if deleteLands {
                #expect(outcome == .deletedHere)
                #expect(try await model.library.personalDevotional(id: id) == nil)
            } else {
                guard case .saved(_, putBack: true) = outcome else { Issue.record("not put back: \(outcome)"); continue }
            }
        }
    }

    /// A Delete here begun once the save is past its first look, while the
    /// library refuses it as not stored: the refused save waits for that
    /// Delete's answer too, and puts the writing back when it fails.
    @Test func aDeleteBegunAsTheSaveWritesIsAnsweredBeforeAPutBack() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        defer { held.release() }
        try await model.library.deletePersonalDevotional(id: id)
        var marked: [WritingHold] = []
        model.heldSaveBeginsToWrite = { marked = WritingChatTurns.beginDelete(of: id) }

        let signal = WaitSignal()
        model.heldSaveWaitsOnADeleteHere = { signal.waited = true; signal.fire() }
        var saving: Task<LibraryModel.HeldWritingSave, Error>!
        await withCheckedContinuation { continuation in
            signal.continuation = continuation
            saving = Task {
                defer { signal.fire() }
                return try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held)
            }
        }
        #expect(signal.waited, "the refused save did not wait on the Delete begun as it wrote")
        WritingChatTurns.endDelete(marked, of: id, deleted: false)

        guard case .saved(_, putBack: true) = try await saving.value else { Issue.record("not put back"); return }
    }

    /// An undo asks about the one companion document it would take back:
    /// edits in another keep only that one.
    @Test func anUndoAsksOfTheDocumentItTakesBack() async {
        let id = freshID()
        let held = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        defer { held.release() }
        held.unsavedDocument = { $0 == "outline.md" }
        #expect(await WritingChatTurns.holdsUnsavedEdits(of: id, document: "outline.md"))
        #expect(await WritingChatTurns.holdsUnsavedEdits(of: id, document: "notes.md") == false)
        #expect(await WritingChatTurns.holdsUnsavedEdits(of: freshID(), document: "outline.md") == false)
    }

    /// A hold given up lets go of what its editor gave it to ask, which
    /// holds the editor, so a closed editor is not kept alive by its hold.
    @Test func aHoldGivenUpLetsGoOfItsEditor() {
        let held = WritingChatTurns.hold(freshID(), revision: .distantPast, digest: nil)
        held.unsavedEdits = { true }
        held.release()
        #expect(held.unsavedEdits == nil)
    }

    /// Deletions here are counted apart: one that deletes nothing leaves
    /// another's mark, and one made stays made.
    @Test func aDeleteHereIsMarkedApartFromAnother() throws {
        let id = freshID()
        let held = WritingChatTurns.hold(id, revision: Date(), digest: nil)
        defer { held.release() }
        let delete = WritingChatTurns.beginDelete(of: id)
        let undo = WritingChatTurns.beginDelete(of: id)
        WritingChatTurns.endDelete(undo, of: id, deleted: false)
        #expect(held.localDelete == .asked)
        WritingChatTurns.endDelete(delete, of: id, deleted: false)
        #expect(held.localDelete == .notAsked)
        WritingChatTurns.endDelete(WritingChatTurns.beginDelete(of: id), of: id, deleted: true)
        WritingChatTurns.endDelete(WritingChatTurns.beginDelete(of: id), of: id, deleted: false)
        #expect(held.localDelete == .done)
    }

    /// An editor opened on the row in the moment the Delete takes it out of
    /// the list is marked with the rest: the list goes first, the marks
    /// after.
    @Test func anEditorOpenedAsTheRowLeavesTheListIsMarked() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        _ = try await model.savePersonalDevotional(writing(id, title: "Altar"))
        var late: WritingHold?
        let watching = model.writings.changes.dropFirst().sink { list in
            if late == nil, !list.contains(where: { $0.id == id }) {
                late = WritingChatTurns.hold(id, revision: Date(), digest: nil)
            }
        }
        defer { watching.cancel(); late?.release() }

        try await model.deletePersonalDevotional(id: id)

        #expect(try #require(late).localDelete == .done)
    }

    /// A hold taken while a deletion here is being made reads it, though
    /// it was not there when the deletion began.
    @Test func aHoldTakenDuringADeleteHereReadsIt() throws {
        let id = freshID()
        let marked = WritingChatTurns.beginDelete(of: id)
        let late = WritingChatTurns.hold(id, revision: Date(), digest: nil)
        defer { late.release() }
        #expect(late.localDelete == .asked)
        WritingChatTurns.endDelete(marked, of: id, deleted: false)
        #expect(late.localDelete == .notAsked)
    }

    /// A hold given up keeps a Delete's mark: the way out's last save,
    /// after the hold went, writes nothing back.
    @Test func aHoldGivenUpKeepsTheDeletesMark() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        try await model.deletePersonalDevotional(id: id)
        held.release()

        #expect(held.localDelete == .done)
        #expect(try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, hold: held) == .deletedHere)
        #expect(try await model.library.personalDevotional(id: id) == nil)
    }

    /// An import's undo is a deletion here: it marks the writing's holds as
    /// a Delete does, and takes them back when it deletes nothing.
    @Test func anImportsUndoMarksTheHoldsAsADeleteDoes() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, _) = try hold(try await model.savePersonalDevotional(writing(id, title: "Imported")))
        defer { held.release() }
        let store = LampMacWritingImportStore(library: model.library) { id, delete in
            try await model.undoingImportedWriting(id: id, delete)
        }
        let current = try #require(try await model.library.personalDevotional(id: id))

        // Edited since the import: not deleted, so not marked.
        #expect(try await store.deleteImportedWriting(id: id, expecting: writing(id, title: "Not as imported")) == false)
        #expect(held.localDelete == .notAsked)

        // Open with edits not yet saved: changes since the import, left.
        var unsaved = true
        held.unsavedEdits = { unsaved }
        #expect(try await store.deleteImportedWriting(id: id, expecting: current) == false)
        #expect(try await model.library.personalDevotional(id: id) != nil)
        unsaved = false

        #expect(try await store.deleteImportedWriting(id: id, expecting: current))
        #expect(held.localDelete == .done)
        // And out of the list at once, before the undo is over, so no other
        // window opens it by an editor the undo has not marked.
        #expect(!model.devotionals.contains { $0.id == id })
    }

    /// A Delete marks the holds of its own writing, by the id's exact bytes.
    @Test func aDeleteMarksOnlyItsOwnWritingsHolds() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let tag = UUID().uuidString
        let composed = "\u{AC00}\(tag)", decomposed = "\u{1100}\u{1161}\(tag)"
        let (other, _) = try hold(try await model.savePersonalDevotional(writing(composed, title: "Other")))
        defer { other.release() }
        let (own, _) = try hold(try await model.savePersonalDevotional(writing(decomposed, title: "Own")))
        defer { own.release() }

        try await model.deletePersonalDevotional(id: decomposed)

        #expect(own.localDelete == .done)
        #expect(other.localDelete == .notAsked)
    }

    /// A writing found gone leaves the list alone, not another whose id is
    /// spelled the same in another Unicode form.
    @Test func aGoneWritingTakesOnlyItsOwnRow() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let composed = "\u{AC00}", decomposed = "\u{1100}\u{1161}"
        let gone = try await model.savePersonalDevotional(writing(composed, title: "Gone"))
        _ = try await model.savePersonalDevotional(writing(decomposed, title: "Kept"))

        try await model.library.deletePersonalDevotional(id: composed)
        let outcome = try await model.savePersonalDevotional(
            writing(composed, title: "Gone, edited"), overCopySavedAt: try #require(gone.lastModified)
        )

        #expect(outcome == .notStored)
        #expect(model.devotionals.map(\.title) == ["Kept"])
    }
}

/// One resume of a waiting test, from whichever comes first.
@MainActor
private final class WaitSignal {
    var waited = false
    var continuation: CheckedContinuation<Void, Never>?

    func fire() {
        continuation?.resume()
        continuation = nil
    }
}
