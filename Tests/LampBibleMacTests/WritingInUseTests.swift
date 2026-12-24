import Foundation
import GRDB
@testable import LampBibleMac
@testable import LampCore
import LampModuleKit
import Testing

/// What can be using a writing here, for the tests below.
enum WritingUseKind: CaseIterable {
    case leavingEditor, workUnderWay, chat
    /// A reply running in a folder nobody has said the writing of, so
    /// Lamp can't say which writing it is.
    case chatInAnUnknownFolder
    case terminal
}

/// Whether a chat runs in a folder nobody can name, whatever other tests'
/// chats are doing (`WritingActivity.testUnnamedChat`).
struct UnnamedChat: SuiteTrait, TestTrait, TestScoping {
    let runs: Bool
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await WritingActivity.$testUnnamedChat.withValue(runs) { try await function() }
    }
}

extension Trait where Self == UnnamedChat {
    static var withoutOthersChats: Self { .init(runs: false) }
    static var withAnUnnamedChat: Self { .init(runs: true) }
}

extension LampLibrary {
    /// The rows a sweep would read now.
    nonisolated func sweepRows() throws -> LampSyncWritingFiles.Rows {
        try Self.writingSweepRows(in: DatabaseQueue(path: Self.userDatabaseURL(inLibraryAt: rootURL).path))
    }

    /// As a pass does it for a client with no writing in use.
    func removeEditableModuleDeletedElsewhere(
        id: String, kind: LampModuleKind, ifUnchangedSince gathered: PersonalRevision?
    ) async throws -> Bool {
        try await removeEditableModuleDeletedElsewhere(
            id: id, kind: kind, ifUnchangedSince: gathered, inUse: [], asking: { [] })
    }
}

/// Whatever is using a writing here keeps its files, in every sweep alike.
extension LibrarySyncControllerPassTests {
    /// Runs `act` with the writing in use.
    private func using(
        _ use: WritingUseKind?, _ id: String, in h: SyncHarness, _ act: () async throws -> Void
    ) async throws {
        try await WritingActivity.$testUnnamedChat.withValue(use == .chatInAnUnknownFolder) {
            let end = use.flatMap { begin($0, id, in: h) }
            defer { end?() }
            try await act()
        }
    }

    /// Starts using a writing, and gives what ends it.
    private func begin(_ use: WritingUseKind, _ id: String, in h: SyncHarness) -> (() -> Void)? {
        switch use {
        case .leavingEditor:
            let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
            hold.leave()
            return { hold.release() }
        case .workUnderWay:
            var work: WritingActivity? = WritingActivity([id])
            return { withExtendedLifetime(work) {}; work = nil }
        case .terminal:
            let launch = UUID(), folder = h.workspace(id)
            WritingActivity.identify(folder, as: id)
            _ = AgentTerminalHolds.shared.claim(launch, in: folder, provider: .claude) {}
            return { AgentTerminalHolds.shared.ended(launch) }
        case .chatInAnUnknownFolder:
            return nil
        case .chat:
            let folder = h.workspace(id)
            WritingActivity.identify(folder, as: id)
            KeptAgentChats.beginTurn(in: folder)
            return { KeptAgentChats.endTurn(in: folder) }
        }
    }

    private func document(_ text: String, beside id: String, in h: SyncHarness) throws {
        try documents(h).write(Data(text.utf8), writingID: id, name: "Outline.md", replacing: nil)
    }

    private func documents(_ h: SyncHarness) -> LampWritingDocumentStore {
        .init(rootURL: LampWritingWorkspace.root(libraryRootURL: h.root))
    }

    /// Saved long before any deletion here.
    private func deck(of id: String, in h: SyncHarness) throws -> URL {
        let store = LampPresentationDeckStore(rootURL: h.root)
        let deck = LampPresentationDeck.starter(title: "Deck", source: .init(kind: .writing, id: id))
        try store.save(deck)
        let url = store.deckFileURL(for: deck.id)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: url.path)
        return url
    }

    private func deletedElsewhere(_ ids: [String], in h: SyncHarness) async throws {
        var ledger = LampPersonalDeletionLedger()
        for id in ids { ledger.recordDeletion(.devotional, id, at: 90_000) }
        try await h.library.mergePersonalDeletionLedger(ledger)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test(arguments: WritingUseKind.allCases)
    func aDeleteLeavesTheDecksOfAWritingInUse(use: WritingUseKind) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let used = UUID().uuidString, free = UUID().uuidString, mine = UUID().uuidString
        try await h.library.savePersonalDevotional(LampDevotional(
            id: mine, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing", title: "Mine", content: "Text"))
        await model.refreshNow()
        try await deletedElsewhere([used, free], in: h)
        let usedDeck = try deck(of: used, in: h), freeDeck = try deck(of: free, in: h), mineDeck = try deck(of: mine, in: h)
        try await using(use, used, in: h) { try await model.deletePersonalDevotional(id: mine) }
        #expect(exists(usedDeck))
        // With no telling whose the folder is, any of them could be in use.
        let unknown = use == .chatInAnUnknownFolder
        #expect(exists(freeDeck) == unknown)
        #expect(exists(mineDeck) == unknown)
    }

    @Test(arguments: WritingUseKind.allCases)
    func aRecoveryLeavesTheDocumentsToWhoeverElseHasThem(use: WritingUseKind) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        try document("Opening", beside: id, in: h)
        let editor = WritingEditorClaim()
        try #require(editor.claim(id))
        defer { editor.release(id) }
        let draft = LampDevotional(id: id, moduleID: "lost", moduleName: "Lost", title: "Dawn", content: "After")
        var recovery: LampWritingRecovery?
        try await using(use, id, in: h) {
            _ = try await model.saveHeldWriting(
                draft, heldAt: nil, editor: editor, onRecovery: { recovery = $0 }, mayPutBack: { true })
        }
        let new = try #require(recovery?.writing.id)
        defer { editor.cancelReservation(); editor.release(new) }
        #expect(try documents(h).documents(writingID: id).map(\.text) == ["Opening"])
        #expect(try documents(h).documents(writingID: new).isEmpty)
        // They follow at the first sync with nobody in the old writing.
        editor.release(id)
        try #require(await h.controller.sync(library: h.library))
        #expect(try documents(h).documents(writingID: id).isEmpty)
        #expect(try documents(h).documents(writingID: new).map(\.text) == ["Opening"])
    }

    enum AssistantPane: CaseIterable { case own, ownWithATurn, anotherWindows }

    /// The recovering editor's own assistant, open and doing nothing, holds
    /// back nothing. One replying does, and so does another window's.
    @Test(arguments: AssistantPane.allCases)
    func aRecoveryTakesTheFilesFromBesideItsOwnIdlePane(pane: AssistantPane) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let id = UUID().uuidString, reviews = LampWritingReviewStore(rootURL: h.root)
        try document("Opening", beside: id, in: h)
        try reviews.save(LampWritingReview(writingID: id))
        let editor = WritingEditorClaim()
        try #require(editor.claim(id))
        defer { editor.release(id) }
        let watch = WritingChatTurns.watch(writingID: id, editor: pane == .anotherWindows ? UUID() : editor.token)
        defer { watch.end() }
        #expect(WritingChatTurns.isWatched(id))
        let draft = LampDevotional(id: id, moduleID: "lost", moduleName: "Lost", title: "Dawn", content: "After")
        var recovery: LampWritingRecovery?
        try await using(pane == .ownWithATurn ? .chat : nil, id, in: h) {
            _ = try await model.saveHeldWriting(
                draft, heldAt: nil, editor: editor, onRecovery: { recovery = $0 }, mayPutBack: { true })
        }
        let new = try #require(recovery?.writing.id)
        defer { editor.cancelReservation(); editor.release(new) }
        #expect(try documents(h).documents(writingID: pane == .own ? new : id).map(\.text) == ["Opening"])
        #expect(try documents(h).documents(writingID: pane == .own ? id : new).isEmpty)
        #expect(try reviews.writingIDs() == [pane == .own ? new : id])
    }

    @Test(arguments: WritingUseKind.allCases)
    func aSyncLeavesTheFilesOfAWritingInUse(use: WritingUseKind) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let used = UUID().uuidString, free = UUID().uuidString
        try await deletedElsewhere([used, free], in: h)
        for id in [used, free] { try document("Opening", beside: id, in: h) }
        let usedDeck = try deck(of: used, in: h), freeDeck = try deck(of: free, in: h)
        try await using(use, used, in: h) { try #require(await h.controller.sync(library: h.library)) }
        #expect(try documents(h).documents(writingID: used).map(\.text) == ["Opening"])
        #expect(exists(usedDeck))
        let unknown = use == .chatInAnUnknownFolder
        #expect(try documents(h).documents(writingID: free).isEmpty == !unknown)
        #expect(exists(freeDeck) == unknown)
        try #require(await h.controller.sync(library: h.library))
        for id in [used, free] { #expect(try documents(h).documents(writingID: id).isEmpty) }
        #expect(!exists(usedDeck) && !exists(freeDeck))
    }

    /// The sources of a writing left alone for a month go from this Mac by
    /// themselves, unless something is using it without an editor open.
    @Test(arguments: [nil, .leavingEditor, .workUnderWay, .terminal] as [WritingUseKind?])
    func oldSourcesStayWhileTheirWritingIsInUse(use: WritingUseKind?) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = SyncHarness.writingID, now = Date()
        try await h.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing", title: "Advent",
            content: "Text", created: now.addingTimeInterval(-90 * 86_400), lastModified: now.addingTimeInterval(-60 * 86_400)
        ), preserveLastModified: true)
        try await h.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await { @LampWritingWorkspaceFiles in
            var ledger = LampWorkspaceFileLedger.load(in: $0)
            ledger.arrivedAt[LampWorkspaceFileLedger.contextKey("history.pdf")] = 0
            try ledger.save(in: $0)
        }(h.workspace)
        h.defaults.set(LampWorkspaceSourceOffload.After.oneMonth.rawValue, forKey: LampWorkspaceSourceOffload.After.settingKey)
        try await using(use, id, in: h) { try #require(await h.controller.sync(library: h.library)) }
        #expect(h.isHere("history.pdf") == (use != nil))
    }
}
