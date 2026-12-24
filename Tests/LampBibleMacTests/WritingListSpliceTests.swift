import Combine
import Foundation
@testable import LampCore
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
    private func model(ai: Bool = false, support: String? = nil) throws -> (model: LibraryModel, root: URL, temporary: TemporaryDefaults) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-splice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let temporary = TemporaryDefaults("lamp.splice.")
        let defaults = temporary.defaults
        if ai { defaults.set(true, forKey: LampPreferenceDefaults.aiFeaturesKey) }
        return (LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: support.map { root.appendingPathComponent($0) }), root, temporary)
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
        let temporary = TemporaryDefaults("lamp.splice.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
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
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        for (id, title) in [("a", "Altar"), ("b", "Bread"), ("c", "Candle")] {
            _ = try await model.savePersonalDevotional(writing(id, title: title))
        }

        _ = try await model.savePersonalDevotional(writing("a", title: "Zeal"))

        #expect(model.devotionals.map(\.title) == ["Bread", "Candle", "Zeal"])
        #expect(try await matchesTheLibrary(model))
    }

    @Test func aSeriesAndADateOrderTheSameWayTheLibraryDoes() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
        let (model, root, temporary) = try model(ai: true, support: "ApplicationSupport")
        defer { temporary.remove() }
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

        await model.takeInRequestedWritings()

        let held = try await model.library.personalDevotional(id: "already-here")
        #expect(held?.title == "What the writer called it")
        #expect(held?.content == "The body the writer wrote.")
        // And the request is forgotten rather than tried again next launch.
        #expect(LampWritingStarts.pending(inApplicationSupport: support).isEmpty)
    }

    #if DEBUG
    @Test func aFullReadKeepsFilledRowsAndPublishesChangesInChunks() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let summaries = model.writings.summaries
        var chunks: [[String]] = []
        var firstFill: [String] = []
        summaries.didPublish = { [weak model] ids in
            if chunks.isEmpty, let model {
                firstFill = model.devotionals.filter {
                    model.writings.summaries.slot(for: $0).entry != nil
                }.map(\.id)
            }
            chunks.append(ids)
        }
        for i in 0..<10 {
            _ = try await model.library.savePersonalDevotional(writing("row-\(i)", title: "Writing \(i)"))
        }
        await model.refreshNow()
        await summaries.batch?.value
        let rows = model.devotionals
        try #require(rows.count == 10)
        #expect(chunks.count > 1)
        #expect(firstFill == chunks.first)
        #expect(firstFill.count < rows.count)
        #expect(chunks.flatMap { $0 } == rows.map(\.id))

        let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, summaries.slot(for: $0)) })
        chunks = []
        let changed = rows[4].id
        var kept: [String] = []
        let observer = model.writings.changes.dropFirst().sink { listed in
            kept = listed.filter {
                let slot = summaries.slot(for: $0)
                return slot === old[$0.id] && slot.entry != nil
            }.map(\.id)
        }
        defer { observer.cancel() }
        _ = try await model.library.savePersonalDevotional(writing(changed, title: "Changed"))
        await model.refreshNow()
        await summaries.batch?.value
        #expect(Set(kept) == Set(rows.map(\.id)).subtracting([changed]))
        #expect(chunks == [[changed]])
        let listed = try #require(model.devotionals.first { $0.id == changed })
        #expect(summaries.slot(for: listed).entry?.snippet == "The body of Changed.")
    }

    @Test func aCancelledBatchKeepsFinishedRowsThatAreStillCurrent() async throws {
        let summaries = WritingRowSummaries()
        let rows = (0..<4).map { writing("id-\($0)", title: "Writing \($0)") }
        let slots = rows.map { summaries.slot(for: $0) }
        let keep = WritingRowSummaries.reusable(from: rows, in: Array(rows.dropFirst()))
        summaries.beforePublishing = { [weak summaries] in summaries?.reset(keeping: keep) }
        summaries.prepareMissing(rows)
        let batch = try #require(summaries.batch)
        await batch.value
        #expect(batch.isCancelled)
        #expect(slots[0].entry == nil)
        #expect(slots.dropFirst().allSatisfy { $0.entry != nil })
    }

    @Test func aSupersededBatchCannotFillItsOldSlots() async throws {
        let summaries = WritingRowSummaries()
        let rows = (0..<9).map { writing("id-\($0)", title: "Writing \($0)") }
        let obsolete = summaries.slot(for: rows[0])
        summaries.prepareMissing(rows)
        let first = try #require(summaries.batch)
        // No hop off main yet, so even a completed chunk is waiting to publish.
        summaries.reset(keeping: WritingRowSummaries.reusable(from: rows, in: Array(rows.dropFirst())))
        let remaining = Array(rows.dropFirst())
        summaries.prepareMissing(remaining)
        #expect(first.isCancelled)
        await first.value
        await summaries.batch?.value
        #expect(obsolete.entry == nil)
        #expect(remaining.allSatisfy { summaries.slot(for: $0).entry != nil })
    }

    @Test func onlyTheThreeSummaryInputsInvalidateASlot() {
        func row(_ title: String = "Title", content: String = "é", json: String? = nil, summary: String? = nil) -> LampDevotional {
            LampDevotional(id: "one", moduleID: "w", moduleName: "Writing", title: title,
                           summary: summary, content: content, contentJSON: json, isEditable: true)
        }
        let original = row()
        let rename = row("New title")
        #expect(WritingRowLabels(original) != WritingRowLabels(rename))
        #expect(WritingRowSummaries.reusable(from: [original], in: [rename]).count == 1)
        for changed in [row(content: "e\u{301}"), row(json: "[]"), row(summary: "New")] {
            #expect(WritingRowSummaries.reusable(from: [original], in: [changed]).isEmpty)
        }
    }
    #endif

    /// A save prepares the row before publishing it.
    @Test func aSavedWritingsRowSummaryIsReadyBeforeItIsListed() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString

        _ = try await model.savePersonalDevotional(writing(id, title: "Lamp"))

        let listed = try #require(model.devotionals.first { $0.id == id })
        #expect(model.writings.summaries.slot(for: listed).entry?.snippet == "The body of Lamp.")
    }

    @Test func aDeletedWritingLeavesTheList() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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

    /// As a pass applies another device's deletion, made a second after the
    /// writing was saved.
    private func deleteElsewhere(_ id: String, in model: LibraryModel) async throws {
        let saved = try #require(try await model.library.personalDevotional(id: id)?.lastModified)
        var ledger = LampPersonalDeletionLedger()
        ledger.set(.init(deletedAt: Int64(saved.timeIntervalSince1970 * 1_000) + 1_000), kind: .devotional, key: id)
        try await model.library.mergePersonalDeletionLedger(ledger)
        try await model.library.applyPersonalDeletionLedger()
        try #require(try await model.library.personalDevotional(id: id) == nil)
    }

    private func freshID() -> String { "held-\(UUID().uuidString)" }

    /// Deleted on another device — by sync, behind the model — an editor's
    /// save puts it back under its own id, and says so.
    @Test func aSaveAfterADeletionElsewherePutsTheWritingBack() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        defer { held.release() }

        try await deleteElsewhere(id, in: model)
        let outcome = try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, mayPutBack: { true })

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

    /// A deletion elsewhere followed by a newer copy coming in: the save
    /// writes nothing over it.
    @Test func aSaveNeverWritesOverANewerCopyPutBackMeanwhile() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let saved = try await model.savePersonalDevotional(writing(id, title: "Altar"))
        let (held, revision) = try hold(saved)
        defer { held.release() }
        try await deleteElsewhere(id, in: model)
        let newer = LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
            title: "Altar, from the phone", content: "Its body.", created: saved.created,
            lastModified: revision.addingTimeInterval(120), isEditable: true
        )
        _ = try await model.library.savePersonalDevotional(newer, preserveLastModified: true)

        #expect(try await model.saveHeldWriting(writing(id, title: "Altar, edited"), heldAt: revision, mayPutBack: { true }) == .newer)
        #expect(try await model.library.personalDevotional(id: id)?.title == "Altar, from the phone")
    }

    /// An undo finds its writings an editor holds, and those only a
    /// workspace file of it names, each once and by title where it has one.
    @MainActor @Test func anUndoFindsItsWritingsOpen() throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let made = freshID(), filed = freshID(), shut = freshID()
        let undo = LampWritingImportUndo(
            id: UUID().uuidString, importedAt: Date(),
            writings: [
                .init(id: made, title: "Altar", written: "{}", previous: nil, addedMedia: []),
                .init(id: shut, title: "Closed", written: "{}", previous: nil, addedMedia: []),
            ],
            decks: [],
            workspaceFiles: [
                .init(writingID: made, kind: .document, name: "outline.md", digest: "", bytes: 0),
                .init(writingID: filed, kind: .document, name: "notes.md", digest: "", bytes: 0),
            ]
        )
        #expect(model.writingsOpen(against: undo).isEmpty)
        let heldMade = WritingChatTurns.hold(made, revision: .distantPast, digest: nil)
        defer { heldMade.release() }
        let heldFiled = WritingChatTurns.hold(filed, revision: .distantPast, digest: nil)
        defer { heldFiled.release() }
        #expect(model.writingsOpen(against: undo) == ["Altar", filed])
        #expect(LibraryModel.undoRefusal(["Altar"]).hasPrefix("\u{201C}Altar\u{201D} is open"))
    }

    /// While an undo weighs a writing, no editor opens it; once it is done,
    /// one can.
    @MainActor @Test func aBarredWritingTurnsAnEditorAway() {
        let id = freshID(), token = UUID()
        WritingChatTurns.bar([id])
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: token) == false)
        #expect(OpenWritingEditors.isOpen(id) == false)
        WritingChatTurns.lift([id])
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: token))
        #expect(OpenWritingEditors.isOpen(id))
        OpenWritingEditors.unregister(writingID: id, token: token)
    }

    /// A pane waiting to open a writing hears when it may: an editor
    /// letting it go, the last save of one leaving landing, a bar lifting.
    /// A bar lifted while another still stands says nothing.
    @MainActor @Test func whatKeepsAWritingClosedSaysWhenItEnds() {
        let id = freshID(), token = UUID()
        var heard: [String] = []
        let observer = NotificationCenter.default.addObserver(
            forName: WritingChatTurns.mayOpenNotification, object: nil, queue: nil
        ) { note in
            if let said = note.object as? String, said == id { heard.append(said) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: token))
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        OpenWritingEditors.unregister(writingID: id, token: token)
        #expect(heard.count == 1)
        #expect(WritingChatTurns.isHeld(id))
        hold.release()
        #expect(heard.count == 2)
        #expect(!WritingChatTurns.isHeld(id))
        hold.release()
        #expect(heard.count == 2)

        WritingChatTurns.bar([id])
        WritingChatTurns.bar([id])
        WritingChatTurns.lift([id])
        #expect(heard.count == 2)
        WritingChatTurns.lift([id])
        #expect(heard.count == 3)
    }

    /// A save from work that outlived its editor — an assistant's draft
    /// landing after the hold was given up — puts back no writing deleted
    /// meanwhile, here or elsewhere: it writes nothing.
    @Test func aSaveAfterTheHoldIsGivenUpPutsNothingBack() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        held.release()
        try await deleteElsewhere(id, in: model)

        let outcome = try await model.saveHeldWriting(
            writing(id, title: "Altar, late"), heldAt: revision, mayPutBack: { [held] in !held.isReleased }
        )
        #expect(outcome == .newer)
        #expect(try await model.library.personalDevotional(id: id) == nil)
        #expect(model.writingsPutBack[LampExactID(id)] == nil)
    }

    /// Share and Export take the writing as stored only once its editor
    /// says what it had is in it; a refusal, or a writing gone, is said and
    /// nothing is taken.
    @Test func shareAndExportTakeOnlyWhatIsStored() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let id = freshID()
        _ = try await model.savePersonalDevotional(writing(id, title: "Altar"))

        let stored = await model.storedWriting(id, title: "Altar", doing: "shared")
        #expect(stored.map { LampExactID($0.id) } == LampExactID(id))
        #expect(model.errorMessage == nil)

        let editor = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) { .unsaved("Full.") }
        #expect(await model.storedWriting(id, title: "Altar", doing: "shared") == nil)
        #expect(model.errorMessage?.contains("could not be saved, so it was not shared") == true)
        editor.release()

        model.errorMessage = nil
        #expect(await model.storedWriting(freshID(), title: "Gone", doing: "exported") == nil)
        #expect(model.errorMessage?.contains("no longer in your library, so it was not exported") == true)
    }

    private func saveModuleWritings(_ ids: [String], in library: LampLibrary) async throws {
        let module = try await library.createEditableModule(kind: .devotional, name: "Study")
        for id in ids {
            try await library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: module.id, moduleName: "Study", title: "Local title",
                content: "Held", isEditable: true
            ))
        }
    }

    @Test func aLocalDeleteLeavesAModuleWritingsDeck() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let held = freshID(), mine = freshID(), draft = freshID()
        let token = UUID()
        try #require(OpenWritingEditors.claim(PaneVisibility(), writingID: draft, token: token))
        defer { OpenWritingEditors.unregister(writingID: draft, token: token) }
        try await saveModuleWritings([held], in: model.library)
        try await model.savePersonalDevotional(writing(mine, title: "Mine"))
        // A deletion from another device still names the writing held here.
        var ledger = LampPersonalDeletionLedger()
        ledger.recordDeletion(.devotional, held, at: 1_700_000_000_000)
        ledger.recordDeletion(.devotional, draft, at: 1_700_000_000_000)
        try await model.library.mergePersonalDeletionLedger(ledger)
        let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
        for id in [held, mine, draft] {
            var deck = LampPresentationDeck(title: id, slides: [
                .init(layout: .scripture, blocks: [.init(kind: .title, text: "Title")])
            ])
            deck.source = LampPresentationSource(kind: .devotional, id: id)
            let url = try store.save(deck)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: url.path
            )
        }
        try #require(store.decks().count == 3)

        await WritingActivity.untilKnown()
        try await model.deletePersonalDevotional(id: mine)

        #expect(Set(try store.decks().map(\.title)) == [held, draft])
    }

    @Test(arguments: [1, 2])
    func handImportNamesSkippedWritingsFromTheFile(count: Int) async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = [writing("a", title: "Advent"), writing("b", title: "   ")]
        try await saveModuleWritings(incoming.prefix(count).map(\.id), in: model.library)
        let file = root.appendingPathComponent("writing.lamp")
        try LampPersonalWritingFile.archive(incoming, moduleID: "writing", name: "Writing").write(to: file)

        let task = try #require(model.openDataFile(file))
        #expect(model.openDataFile(file) == nil)
        await task.value
        #expect(!model.isImportingStudyData)

        let expected = count == 1
            ? "Skipped 1 writing another module already holds: Advent"
            : "Skipped 2 writings another module already holds: Untitled, Advent"
        #expect(model.errorMessage == expected)
    }

    /// A Delete of a writing an editor holds closes that editor first, and
    /// deletes once its way out is done: the way out's last save lands,
    /// then the deletion, which stands for sync to carry. No editor opens
    /// the writing meanwhile.
    @Test func aDeleteClosesTheEditorAndWaitsForItsWayOut() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        // Only an upper bound: the way out's release, not the deadline, lets
        // the Delete go on.
        model.deleteWaitsForEditors = .seconds(600)
        let id = freshID(), token = UUID()
        let (held, revision) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        var openedWhileClosing: Bool?
        var wayOut: Task<Void, Error>?
        let closing = model.writingsToClose.sink { asked in
            guard LampExactID(asked) == LampExactID(id) else { return }
            openedWhileClosing = OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: token)
            if openedWhileClosing == true { OpenWritingEditors.unregister(writingID: id, token: token) }
            wayOut = Task {
                defer { held.release() }
                _ = try await model.saveHeldWriting(writing(id, title: "Altar, last words"), heldAt: revision, mayPutBack: { true })
            }
        }
        defer { closing.cancel() }

        try await model.deletePersonalDevotional(id: id)

        try await #require(wayOut).value
        #expect(openedWhileClosing == false)
        #expect(try await model.library.personalDevotional(id: id) == nil)
        #expect(model.devotionals.isEmpty)
        let entry = try #require(try await model.library.personalDeletionLedger().entry(.devotional, id))
        #expect(entry.isDeleted(itemModified: nil))
        #expect(WritingChatTurns.isBarred(id) == false)
    }

    /// An editor whose way out does not finish leaves its writing: the
    /// Delete gives up, deletes nothing, says so, and lifts its bar.
    @Test func aDeleteGivesUpOnAnEditorThatDoesNotFinish() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        // Expired at once: what is tested is giving up, not the waiting.
        model.deleteWaitsForEditors = .zero
        let id = freshID()
        let (held, _) = try hold(try await model.savePersonalDevotional(writing(id, title: "Altar")))
        defer { held.release() }

        await #expect(throws: LibraryModel.WritingStillSaving.self) {
            try await model.deletePersonalDevotional(id: id)
        }
        #expect(try await model.library.personalDevotional(id: id) != nil)
        #expect(model.devotionals.map(\.id) == [id])
        #expect(WritingChatTurns.isBarred(id) == false)
    }

    /// A writing found gone leaves the list alone, not another whose id is
    /// spelled the same in another Unicode form.
    @Test func aGoneWritingTakesOnlyItsOwnRow() async throws {
        let (model, root, temporary) = try model()
        defer { temporary.remove() }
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
