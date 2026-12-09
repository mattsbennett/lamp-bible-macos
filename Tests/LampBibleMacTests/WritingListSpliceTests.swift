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

    /// Sync deletes a writing in the library, behind the model: an editor's
    /// save of it afterwards writes nothing, and the row leaves the list.
    @Test func aHeldSaveOfAWritingSyncDeletedWritesNothing() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try await model.savePersonalDevotional(writing("a", title: "Altar"))
        let held = try #require(saved.lastModified)

        try await model.library.deletePersonalDevotional(id: "a")
        let outcome = try await model.savePersonalDevotional(writing("a", title: "Altar, edited"), overCopySavedAt: held)

        #expect(outcome == .notStored)
        #expect(model.devotionals.isEmpty)
        #expect(try await model.library.personalDevotional(id: "a") == nil)
    }

    /// A writing deleted and then put back from an older copy saves again
    /// from that copy's revision.
    @Test func aWritingPutBackSavesFromItsRevision() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = try await model.savePersonalDevotional(writing("a", title: "Altar"))
        try await model.deletePersonalDevotional(id: "a")
        _ = try await model.library.savePersonalDevotional(older, preserveLastModified: true)
        await model.refreshNow()
        let held = try #require(model.devotionals.first?.lastModified)

        let outcome = try await model.savePersonalDevotional(writing("a", title: "Altar, again"), overCopySavedAt: held)

        guard case .saved = outcome else { Issue.record("refused: \(outcome)"); return }
        #expect(model.devotionals.map(\.title) == ["Altar, again"])
    }

    /// Deleted here is said only of a deletion made through the model after
    /// the editor noted the count, and only of that exact id.
    @Test func deletedHereIsOnlyTheOwnersDeletionSinceTheEditorOpened() async throws {
        let (model, root) = try model()
        defer { try? FileManager.default.removeItem(at: root) }
        let composed = "\u{AC00}", decomposed = "\u{1100}\u{1161}"
        for id in ["a", "b", composed] { _ = try await model.savePersonalDevotional(writing(id, title: id)) }

        let opened = model.personalDeletionCount
        try await model.deletePersonalDevotional(id: "a")
        try await model.library.deletePersonalDevotional(id: "b")
        try await model.deletePersonalDevotional(id: composed)

        #expect(model.wasDeletedHere("a", since: opened))
        #expect(!model.wasDeletedHere("a", since: model.personalDeletionCount), "opened after it went")
        #expect(!model.wasDeletedHere("b", since: opened), "deleted by sync")
        #expect(model.wasDeletedHere(composed, since: opened))
        #expect(!model.wasDeletedHere(decomposed, since: opened), "another writing's id")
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
