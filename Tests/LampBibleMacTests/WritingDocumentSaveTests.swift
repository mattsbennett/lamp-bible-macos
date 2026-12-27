import AppKit
import Foundation
import GRDB
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// A document the person saves beside a writing whose row has gone.
@Suite(.serialized, .withoutOthersChats)
@MainActor
struct WritingDocumentSaveTests {
    private static let written: Int64 = 1_700_000_000_000

    /// A writing with an open document, held as its editor holds it.
    @MainActor private final class Editor {
        let temporary = TemporaryDefaults("lamp.docsave.")
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("lamp-docsave-\(UUID().uuidString)", isDirectory: true)
        let id = "docsave-\(UUID().uuidString)"
        let model: LibraryModel
        let documents = WritingWorkspaceDocuments()
        let saves = UnrecordedDocumentSaves()
        let hold: WritingHold
        let text: LampDevotional
        private(set) var putBacks: [Task<LibraryModel.HeldWritingSave, any Error>] = []

        var workspace: URL { LampWritingWorkspace.url(libraryRootURL: root, writingID: id) }
        var file: URL { workspace.appendingPathComponent("outline.md") }

        init() async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            model = LibraryModel(
                library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
            let draft = LampDevotional(
                id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
                title: "Altar", content: "Its body.", isEditable: true)
            text = try await LampLibrary.$fixedMilliseconds.withValue(WritingDocumentSaveTests.written) {
                [model] in try await model.savePersonalDevotional(draft)
            }
            hold = WritingChatTurns.hold(id, revision: try #require(text.lastModified), digest: nil)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try Data("Outline".utf8).write(to: file)
            _ = documents.open(
                try WorkspaceTextFileStore.openableSnapshot(at: file, in: workspace), in: workspace, byHand: false,
                reconcileReviews: { _ in })
        }

        func close() {
            hold.release()
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }

        func deleteElsewhere(at time: Int64 = WritingDocumentSaveTests.written + 1_000) async throws {
            var ledger = LampPersonalDeletionLedger()
            ledger.set(.init(deletedAt: time), kind: .devotional, key: id)
            try await model.library.mergePersonalDeletionLedger(ledger)
            try await model.library.applyPersonalDeletionLedger()
            try #require(try await model.library.personalDevotional(id: id) == nil)
        }

        /// As `DevotionalEditorView.saveWorkspaceDocument` saves, then puts
        /// the writing back from the text held, which nobody has changed.
        @discardableResult
        func save(
            _ words: String, intent: WorkspaceDocumentSave.Intent = .edit, writes given: LampPendingWrites? = nil
        ) throws -> Task<Void, Never>? {
            let document = try #require(documents.all.first)
            if case .edit = intent { documents.takeFromSurface(words, in: document.id) }
            let edited = try #require(documents.all.first)
            let saved = try #require(documents.save(
                edited, in: workspace, closed: false, intent: intent,
                savedBy: .person(besideWriting: id, in: model.library)))
            let writes = given ?? LampPendingWrites()
            return saves.take(saved.outcome, for: id, writes: writes) { [self] in
                // As the editor's save counts itself.
                writes.begin()
                putBacks.append(Task {
                    defer { writes.end() }
                    return try await model.saveHeldWriting(
                        text, heldAt: text.lastModified, mayPutBack: { [hold] in !hold.isReleased })
                })
            }
        }

        func onDisk() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        /// Another write, holding the library until it is let go.
        func busy() throws -> DatabaseQueue {
            var configuration = Configuration()
            configuration.allowsUnsafeTransactions = true
            let other = try DatabaseQueue(
                path: LampLibrary.userDatabaseURL(inLibraryAt: root).path, configuration: configuration)
            try other.inDatabase { try $0.execute(sql: "BEGIN IMMEDIATE") }
            return other
        }
    }

    private func withEditor(_ body: (Editor) async throws -> Void) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        try await body(editor)
    }

    enum Intent: CaseIterable { case edit, keepMine, restore }

    /// The writing's own text has not changed, and nothing has told the list
    /// that the row has gone.
    @Test(arguments: Intent.allCases)
    func aDocumentSavedAfterADeletionElsewhereBringsTheWritingBack(_ intent: Intent) async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            switch intent {
            case .edit:
                try editor.save("Edited")
            case .keepMine:
                editor.documents.takeFromSurface("Edited", in: "outline.md")
                try Data("Theirs".utf8).write(to: editor.file)
                let document = try #require(editor.documents.all.first)
                #expect(editor.documents.save(document, in: editor.workspace, closed: false) == nil)
                try editor.save("Edited", intent: .keepMine("Theirs"))
            case .restore:
                try editor.save("Edited", intent: .restore("Edited", replacing: "Outline"))
            }
            #expect(try editor.onDisk() == "Edited")
            try #require(editor.putBacks.count == 1)
            guard case .saved(let back, putBack: true) = try await editor.putBacks[0].value else {
                Issue.record("not put back"); return
            }
            #expect(back.content == "Its body.")
            #expect(try await editor.model.library.personalDevotional(id: editor.id)?.title == "Altar")
            // The writing is stored now, so a save asks for nothing more.
            try editor.save("Edited again")
            #expect(editor.putBacks.count == 1)
        }
    }

    /// Dated later than the save by another device's clock: core says
    /// `before`, and an editor still holding the text answers the same way.
    @Test func aDeletionDatedAfterTheSaveIsAnsweredByAnOpenEditor() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere(at: 4_000_000_000_000)
            try editor.save("Edited")
            try #require(editor.putBacks.count == 1)
            guard case .saved(_, putBack: true) = try await editor.putBacks[0].value else {
                Issue.record("not put back"); return
            }
        }
    }

    @Test func aDeletionOnThisMacIsNotUndone() async throws {
        try await withEditor { editor in
            // By another process, so no editor here was closed for it.
            try await editor.model.library.deletePersonalDevotional(id: editor.id)
            try editor.save("Still on screen")
            #expect(editor.putBacks.isEmpty)
            #expect(editor.documents.all.first?.text == "Still on screen")
            // An edit of the writing's own text comes to the same.
            let outcome = try await editor.model.saveHeldWriting(
                editor.text, heldAt: editor.text.lastModified, mayPutBack: { true })
            #expect(outcome == .deletedHere)
            #expect(try await editor.model.library.personalDevotional(id: editor.id) == nil)
            #expect(editor.model.startedWritingMessage == nil)
        }
    }

    @Test func aSaveTheLibraryIsTooBusyForIsKeptAndTriedAgain() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let saver = LampDocumentSaver.person(besideWriting: editor.id, in: editor.model.library)
            #expect(saver.patience == 0, "the main thread would wait for the library")
            let other = try editor.busy()
            // Answered with the library still held, and the words are written.
            let retry = try #require(try editor.save("Edited"))
            #expect(try editor.onDisk() == "Edited")
            #expect(editor.saves.writingIDs == [editor.id] && editor.putBacks.isEmpty)
            await retry.value
            #expect(editor.saves.writingIDs == [editor.id] && editor.putBacks.isEmpty)
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            await editor.saves.retryAll()
            #expect(editor.saves.writingIDs.isEmpty)
            try #require(editor.putBacks.count == 1)
            guard case .saved(_, putBack: true) = try await editor.putBacks[0].value else {
                Issue.record("not put back"); return
            }
        }
    }

    /// The library let go a moment later: no pass is waited for. Another
    /// retry at the same time answers it only once.
    @Test func aKeptSaveIsTriedAgainAtOnce() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            let retry = try #require(try editor.save("Edited"))
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            await retry.value
            #expect(editor.saves.writingIDs.isEmpty && editor.putBacks.count == 1)
        }
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            await (try editor.save("Edited"))?.value
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            async let first: Void = editor.saves.retryAll()
            async let second: Void = editor.saves.retryAll()
            _ = await (first, second)
            #expect(editor.saves.writingIDs.isEmpty && editor.putBacks.count == 1)
        }
    }

    /// A later save the library did take down answers for an earlier one.
    @Test func aLaterSaveAnswersForOneStillKept() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            let retry = try #require(try editor.save("Edited"))
            await retry.value
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            try editor.save("Edited again")
            #expect(editor.saves.writingIDs.isEmpty)
            await editor.saves.retryAll()
            #expect(editor.putBacks.count == 1)
        }
    }

    /// Writes `name` beside the writing with the library too busy to say,
    /// and hands over what came of it.
    @discardableResult
    private func keep(_ name: String, in editor: Editor, putBack: @escaping @MainActor () -> Void) throws -> Task<Void, Never>? {
        let store = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root))
        let outcome = try #require(try store.write(
            Data("Words".utf8), writingID: editor.id, name: name, replacing: nil,
            savedBy: .person(besideWriting: editor.id, in: editor.model.library)))
        return editor.saves.take(
            outcome, for: editor.id, document: (name, "Words"), writes: LampPendingWrites(), putBack: putBack)
    }

    /// The library asks each document's own file whether it is still there,
    /// so one that goes says nothing of the other. However many bring the
    /// writing back, it is put back once.
    @Test(arguments: ["a.md", "b.md", nil])
    func eachDocumentStillOwedIsAnsweredForItself(gone: String?) async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            var putBacks = 0
            for name in ["a.md", "b.md"] { try keep(name, in: editor) { putBacks += 1 } }
            await editor.saves.retryAll()
            try #require(editor.saves.writingIDs == [editor.id] && putBacks == 0)
            if let gone { try FileManager.default.removeItem(at: editor.workspace.appendingPathComponent(gone)) }
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            await editor.saves.retryAll()
            #expect(putBacks == 1 && editor.saves.writingIDs.isEmpty)
            #expect(try editor.model.library.sweepRows().awaiting == [editor.id])
        }
    }

    /// The later document is answered at once, and only for itself.
    @Test func anAnswerForOneDocumentLeavesAnotherOwed() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            var putBacks: [String] = []
            await (try keep("a.md", in: editor) { putBacks.append("a.md") })?.value
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            #expect(try keep("b.md", in: editor) { putBacks.append("b.md") } == nil)
            #expect(putBacks == ["b.md"] && editor.saves.writingIDs == [editor.id])
            await editor.saves.retryAll()
            #expect(putBacks == ["b.md", "a.md"] && editor.saves.writingIDs.isEmpty)
        }
    }

    #if DEBUG
    /// An editor going waits for what an earlier retry has still to tell it.
    @Test func aRetryWaitsForTheOneAlreadyGoing() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let (opened, gate) = AsyncStream<Void>.makeStream()
            var tries = 0
            editor.saves.testBeforeTry = {
                tries += 1
                if tries == 1 { for await _ in opened { break } }
            }
            let other = try editor.busy()
            try editor.save("Edited")
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            var told: Int?
            let closing = Task {
                await editor.saves.retry(editor.id)
                told = editor.putBacks.count
            }
            while tries == 0 { await Task.yield() }
            for _ in 0..<20 { await Task.yield() }
            #expect(told == nil)
            gate.yield()
            await closing.value
            #expect(told == 1 && tries == 1 && editor.saves.writingIDs.isEmpty)
        }
    }

    /// The one already going finds the library still busy. Both that waited
    /// for it share one more try.
    @Test func aSaveStillKeptAfterTheRetryGoingIsTriedOnceMore() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let other = try editor.busy()
            var tries = 0
            editor.saves.testBeforeTry = {
                tries += 1
                if tries == 2 { try? other.inDatabase { try $0.execute(sql: "ROLLBACK") } }
            }
            try editor.save("Edited")
            while tries == 0 { await Task.yield() }
            async let first: Void = editor.saves.retry(editor.id)
            async let second: Void = editor.saves.retry(editor.id)
            _ = await (first, second)
            #expect(tries == 2 && editor.putBacks.count == 1 && editor.saves.writingIDs.isEmpty)
        }
    }
    #endif

    enum Library: CaseIterable { case hasNoRow, hasTheRow, cannotBeRead }

    /// A save beside the writing said it was deleted here. The list is only
    /// changed for what the library itself says of the row now.
    @Test(arguments: Library.allCases)
    func aRowLeavesTheListOnlyWhereTheLibraryHasNone(_ library: Library) async throws {
        try await withEditor { editor in
            let (model, id) = (editor.model, editor.id)
            if library != .hasTheRow { try await model.library.deletePersonalDevotional(id: id) }
            if library == .cannotBeRead {
                let database = LampLibrary.userDatabaseURL(inLibraryAt: editor.root)
                try FileManager.default.removeItem(at: database)
                try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
            }
            try #require(model.devotionals.map(\.id) == [id])
            #expect(await model.dropWritingDeletedHere(id: id)?.id == (library == .hasTheRow ? id : nil))
            #expect(model.devotionals.map(\.id) == (library == .hasNoRow ? [] : [id]))
        }
    }

    @Test func aSaveOwedDuringAnotherFollowsIt() {
        let writes = WritingEditorWrites()
        #expect(!writes.isBusy && !writes.saveAfterThis() && writes.beginStorage())
        // Nothing on screen says so while it stores a picture.
        #expect(writes.isBusy && writes.saveAfterThis())
        #expect(writes.finish())
        #expect(writes.beginSave() && writes.isBusy && !writes.finish() && !writes.isBusy)
    }

    /// Lamp quits with a save still kept, by which time its editor may have
    /// closed: the save is tried once more, and waited for with what it asks.
    @Test(arguments: [true, false])
    func quittingTriesAKeptSaveAgain(editorOpen: Bool) async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let writes = LampPendingWrites()
            let other = try editor.busy()
            await (try editor.save("Edited", writes: writes))?.value
            try #require(editor.saves.writingIDs == [editor.id] && writes.isQuiet)
            #expect(writes.registrationCount == 1)
            if !editorOpen { editor.hold.release() }
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            await withCheckedContinuation { quiet in
                if writes.flushAll(onQuiet: { quiet.resume() }) {
                    Issue.record("nothing was waited for")
                    quiet.resume()
                }
            }
            #expect(editor.saves.writingIDs.isEmpty && writes.registrationCount == 0)
            // Either way the library knows its files are wanted.
            let row = try await editor.model.library.personalDevotional(id: editor.id)
            let waiting = try editor.model.library.sweepRows().awaiting
            #expect((row != nil) == editorOpen && waiting == (editorOpen ? [] : [editor.id]))
        }
    }

    /// Its last save can still bring the writing back once its view has gone.
    @Test func aSweepLeavesAWritingWhoseEditorIsLeaving() async throws {
        try await withEditor { editor in
            let token = UUID()
            OpenWritingEditors.register(PaneVisibility(), writingID: editor.id, token: token)
            let url = try deck(of: editor)
            try await editor.deleteElsewhere()
            editor.hold.leave()
            OpenWritingEditors.unregister(writingID: editor.id, token: token)
            #expect(!OpenWritingEditors.isOpen(editor.id))
            #expect(WritingActivity.inUse()?.contains(editor.id) == true)
            try await deleteAnother(in: editor)
            #expect(FileManager.default.fileExists(atPath: url.path))
            editor.hold.release()
            #expect(WritingActivity.inUse()?.contains(editor.id) == false)
            try await deleteAnother(in: editor)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func aSweepAsksOnlyWhoStillNeedsTheFiles() throws {
        let id = "use-\(UUID().uuidString)", token = UUID()
        OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token)
        #expect(WritingActivity.inUse()?.contains(id) == true)
        OpenWritingEditors.unregister(writingID: id, token: token)
        #expect(WritingActivity.inUse()?.contains(id) == false)
    }

    /// The module this writing was in is deleted on this Mac, by another
    /// process, with its editor open, or gone by the time its save lands.
    /// The list still has the row until then, and an editor would take one
    /// left there for a newer copy.
    @Test(arguments: [true, false])
    func aModuleDeletedOnThisMacIsNotRecoveredFrom(editorOpen: Bool) async throws {
        try await withEditor { editor in
            let library = editor.model.library
            _ = try await library.createEditableModule(kind: .devotional, name: "Study", id: "study", renamedAt: 1_000)
            let held = try await library.savePersonalDevotional(LampDevotional(
                id: "lesson", moduleID: "study", moduleName: "Study", title: "Lesson", content: "Words."))
            await editor.model.refreshNow()
            try #require(Set(editor.model.devotionals.map(\.id)) == [editor.id, "lesson"])
            try await library.deleteEditableModule(id: "study")
            let outcome = try await editor.model.saveHeldWriting(
                held, heldAt: held.lastModified, mayPutBack: { editorOpen })
            #expect(outcome == (editorOpen ? .deletedHere : .newer))
            #expect(editor.model.devotionals.map(\.id) == [editor.id])
            #expect(try await library.personalDevotionals().map(\.id) == [editor.id])
            #expect(editor.model.startedWritingMessage == nil)
        }
    }

    @Test func aRecoveredCopySavedAsANewDocumentSaysWhoSavedIt() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let copy = DevotionalAgentRevision(
                kind: .userEdit, beforeMarkdown: "", afterMarkdown: "Kept words")
            var made: WorkspaceNewDocument?
            await editor.documents.createFromRecovery(
                copy, named: "Found", in: editor.workspace,
                savedBy: .person(besideWriting: editor.id, in: editor.model.library), writes: LampPendingWrites()
            ) { made = try? $0.get() }.value
            guard case .recorded(.awaitsItsWriting)? = made?.outcome else {
                Issue.record("\(String(describing: made?.outcome))"); return
            }
        }
    }

    /// The save was made beside a writing whose module had gone. Recovery
    /// moved its document to a copy under a new ID before the library had
    /// heard of it, so the old ID is owed nothing, nor is the copy. A save
    /// that another editor made keeps its document where it is.
    @Test(arguments: [true, false]) func aSaveKeptForARecoveredWritingAsksForNothing(own: Bool) async throws {
        try await withEditor { editor in
            let library = LampLibrary(rootURL: editor.root, movesWritingFiles: true)
            let model = LibraryModel(
                library: library, defaults: editor.temporary.defaults, agentApplicationSupportURL: nil)
            _ = try await library.createEditableModule(kind: .devotional, name: "Study", id: "study", renamedAt: 1_000)
            let id = "docsave-\(UUID().uuidString)"
            let held = try await library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: "study", moduleName: "Study", title: "Lesson", content: "Words."))
            // As a deletion on another device leaves it.
            try await library.deleteEditableModule(id: "study")
            let other = try editor.busy()
            try other.inDatabase { db in
                try db.execute(sql: "UPDATE absent_writings SET deleted_here = 0")
                try db.execute(sql: "COMMIT; BEGIN IMMEDIATE")
            }
            let documents = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root))
            let outcome = try #require(try documents.write(
                Data("Edited".utf8), writingID: id, name: "outline.md", replacing: nil,
                savedBy: .person(besideWriting: id, in: library)))
            var putBacks = 0
            let claim = WritingEditorClaim()
            defer { claim.cancelReservation() }
            await editor.saves.take(
                outcome, for: id, editor: own ? claim.token : UUID(), writes: LampPendingWrites()) { putBacks += 1 }?.value
            try #require(editor.saves.writingIDs == [id])
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }

            guard case .saved(let copy, _) = try await model.saveHeldWriting(
                held, heldAt: held.lastModified, editor: claim, mayPutBack: { true }
            ) else { Issue.record("not recovered"); return }
            #expect(try documents.documents(writingID: own ? copy.id : id).map(\.text) == ["Edited"])
            guard own else { return }
            await editor.saves.retryAll()
            #expect(editor.saves.writingIDs.isEmpty && putBacks == 0)
            #expect(try editor.model.library.sweepRows().awaiting.isEmpty)
        }
    }

    // MARK: - A Delete here

    /// Another process deleted the writing. The files of both documents go
    /// with it, so the text of both is handed back, and nothing is put back.
    @Test(arguments: [false, true])
    func theTextOfDocumentsBesideAWritingDeletedHereIsHandedBack(theLastIsAnsweredAtOnce: Bool) async throws {
        try await withEditor { editor in
            let library = editor.model.library
            try await library.deletePersonalDevotional(id: editor.id)
            let other = try editor.busy()
            let store = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root))
            var handed: [[String: String]] = []
            @MainActor func save(_ name: String, _ text: String, replacing old: String? = nil) throws -> Task<Void, Never>? {
                let outcome = try #require(try store.write(
                    Data(text.utf8), writingID: editor.id, name: name, replacing: old.map { Data($0.utf8) },
                    savedBy: .person(besideWriting: editor.id, in: library)))
                return editor.saves.take(outcome, for: editor.id, document: (name, text), writes: LampPendingWrites(),
                                         deletedHere: { handed.append($0) }) { Issue.record("put back") }
            }
            _ = try save("notes.md", "First")
            _ = try save("notes.md", "Second", replacing: "First")
            if !theLastIsAnsweredAtOnce { _ = try save("later.md", "Later") }
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            if theLastIsAnsweredAtOnce { _ = try save("later.md", "Later") }
            await editor.saves.retryAll()
            #expect(handed == [["notes.md": "Second", "later.md": "Later"]])
            #expect(editor.saves.writingIDs.isEmpty)
        }
    }

    /// Deleted here, a writing has nothing more to be told, so a save the
    /// library never took down doesn't keep its decks.
    @Test(arguments: [false, true])
    func aDeleteHereTakesTheDecksOfASaveStillToBeRecorded(withItsModule: Bool) async throws {
        try await withEditor { editor in
            let model = editor.model
            var id = editor.id
            if withItsModule {
                _ = try await model.library.createEditableModule(
                    kind: .devotional, name: "Study", id: "study", renamedAt: 1_000)
                id = "docsave-\(UUID().uuidString)"
                _ = try await model.library.savePersonalDevotional(LampDevotional(
                    id: id, moduleID: "study", moduleName: "Study", title: "Lesson", content: "Words."))
                await model.refreshNow()
            }
            let url = try deck(of: editor, id: id)
            editor.hold.release()
            let nowhere = LampDocumentSaver.person(
                writingID: id, inLibraryAt: editor.root.appendingPathComponent("none"), waitingUpTo: 0)
            let outcome = try #require(try LampWritingDocumentStore(
                rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root)
            ).write(Data("Edited".utf8), writingID: id, name: "notes.md", replacing: nil, savedBy: nowhere))
            let saves = UnrecordedDocumentSaves.shared
            await saves.take(outcome, for: id, writes: LampPendingWrites()) {}?.value
            defer { saves.forget([id]) }
            try #require(saves.writingIDs.contains(id))
            if withItsModule {
                let module = try #require(model.editableWritingModules.first)
                try await model.deleteEditableModule(try #require(try await model.deletionOfModule(module)))
            } else {
                try await model.deletePersonalDevotional(id: id)
            }
            #expect(!saves.writingIDs.contains(id))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// The writing went with its module, but the Delete is still the
    /// person's last word on it.
    @Test func aDeleteThatFindsTheModuleGoneForgetsASaveStillToBeRecorded() async throws {
        try await withEditor { editor in
            editor.hold.release()
            let (id, saves) = (editor.id, UnrecordedDocumentSaves.shared)
            let nowhere = LampDocumentSaver.person(
                writingID: id, inLibraryAt: editor.root.appendingPathComponent("none"), waitingUpTo: 0)
            let outcome = try #require(try LampWritingDocumentStore(
                rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root)
            ).write(Data("Edited".utf8), writingID: id, name: "notes.md", replacing: nil, savedBy: nowhere))
            await saves.take(outcome, for: id, writes: LampPendingWrites()) {}?.value
            defer { saves.forget([id]) }
            try #require(saves.writingIDs.contains(id))
            await #expect(throws: LampLibraryError.self) {
                try await editor.model.deletePersonalDevotional(id: id, moduleID: "gone")
            }
            #expect(!saves.writingIDs.contains(id))
        }
    }

    /// A retry can wait a second for the library, which is no reason to keep
    /// the files of a writing deleted here.
    @Test func aSaveForgottenDuringItsRetryLetsGoOfTheFiles() async throws {
        try await withEditor { editor in
            try await editor.deleteElsewhere()
            let writes = LampPendingWrites()
            let other = try editor.busy()
            let retry = try #require(try editor.save("Edited", writes: writes))
            editor.hold.release()
            // Queued behind the retry, so run once that waits for the library.
            await Task {}.value
            #expect(!writes.isQuiet && WritingActivity.inUse()?.contains(editor.id) == true)
            editor.saves.forget([editor.id])
            #expect(WritingActivity.inUse()?.contains(editor.id) == false && writes.registrationCount == 0)
            try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
            await retry.value
            #expect(editor.putBacks.isEmpty && writes.isQuiet)
        }
    }

    // MARK: - A sync pass

    /// `never`: the library can't be told however often it is asked.
    @Test(arguments: [false, true])
    func aPassLeavesTheFilesOfASaveStillToBeRecorded(never: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = "docsave-\(UUID().uuidString)"
        _ = try await LampLibrary.$fixedMilliseconds.withValue(Self.written) {
            try await h.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
                title: "Altar", content: "Its body."))
        }
        let documents = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: h.root))
        try documents.write(Data("Outline".utf8), writingID: id, name: "outline.md", replacing: nil)
        try #require(await h.controller.sync(library: h.library))
        var ledger = LampPersonalDeletionLedger()
        ledger.set(.init(deletedAt: Self.written + 1_000), kind: .devotional, key: id)
        try await h.library.mergePersonalDeletionLedger(ledger)
        try await h.library.applyPersonalDeletionLedger()

        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let other = try DatabaseQueue(
            path: LampLibrary.userDatabaseURL(inLibraryAt: h.root).path, configuration: configuration)
        try other.inDatabase { try $0.execute(sql: "BEGIN IMMEDIATE") }
        let saver = never
            ? LampDocumentSaver.person(writingID: id, inLibraryAt: h.root.appendingPathComponent("none"), waitingUpTo: 0)
            : .person(besideWriting: id, in: h.library)
        let outcome = try #require(try documents.write(
            Data("Edited".utf8), writingID: id, name: "outline.md", replacing: Data("Outline".utf8), savedBy: saver))
        let saves = UnrecordedDocumentSaves.shared
        await saves.take(outcome, for: id, writes: LampPendingWrites()) {}?.value
        defer { saves.take(.recorded(.kept), for: id) {} }
        try #require(saves.writingIDs.contains(id))
        try other.inDatabase { try $0.execute(sql: "ROLLBACK") }

        try #require(await h.controller.sync(library: h.library))
        #expect(saves.writingIDs.contains(id) == never)
        #expect(try documents.documents(writingID: id).map(\.text) == ["Edited"])
    }

    #if DEBUG
    /// When the library takes down a document saved beside a rescued writing,
    /// and whose save it is.
    enum RescuedSave: CaseIterable {
        case recordedFirst, stillKept, stillKeptForAnotherEditor, writtenSince

        /// Another editor's save still kept is a use of the old writing's
        /// files, so the recovery leaves them for the next pass.
        var goesWithTheRecovery: Bool { self == .recordedFirst || self == .stillKept }
    }

    /// A sync rescued the writing while its editor was open, and the editor
    /// then goes on with a copy under another ID. A document saved beside the
    /// old one, that the library was too busy to hear of, goes to that copy:
    /// with its other files, or by the next pass if another editor's save was
    /// still kept or it was written since.
    @Test(arguments: RescuedSave.allCases)
    func aSaveStillToBeRecordedFollowsTheRescuedWriting(_ order: RescuedSave) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = UUID().uuidString, editor = WritingEditorClaim()
        let talk = { LampDevotional(id: id, moduleID: "talks", moduleName: "Talks", title: "Dawn", content: $0) }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let original = try await LampLibrary.$fixedMilliseconds.withValue(20_500) {
            _ = try await h.library.createEditableModule(kind: .devotional, name: "Talks", id: "talks", renamedAt: 1_000)
            return try await h.library.savePersonalDevotional(talk("Before"))
        }
        await model.refreshNow()
        try #require(editor.claim(id))
        defer { editor.release(id) }
        _ = try await h.attach("Letter.txt", "A source", to: id)
        try h.noteShared("Writing/talks.lamp")
        let manifest = try LampSyncLibraryManifest().removing("Writing/talks.lamp", at: 30_000, revision: nil)
        h.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        try #require(await h.controller.sync(library: h.library))
        try #require(try await h.library.heldWriting(id: id) == nil)

        let documents = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: h.root))
        let saves = UnrecordedDocumentSaves()
        defer { saves.forget([id]) }
        let (opened, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        saves.testBeforeTry = { for await _ in opened {} }
        let saver = order == .stillKeptForAnotherEditor ? WritingEditorClaim() : editor
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let other = try DatabaseQueue(
            path: LampLibrary.userDatabaseURL(inLibraryAt: h.root).path, configuration: configuration)
        var putBacks = 0
        func save() throws -> Task<Void, Never>? {
            try other.inDatabase { try $0.execute(sql: "BEGIN IMMEDIATE") }
            defer { try? other.inDatabase { try $0.execute(sql: "ROLLBACK") } }
            let outcome = try #require(try documents.write(
                Data("Edited".utf8), writingID: id, name: "outline.md", replacing: nil,
                savedBy: .person(besideWriting: id, in: h.library)))
            guard case .notRecorded = outcome else { Issue.record("busy"); return nil }
            return saves.take(outcome, for: id, editor: saver.token, writes: LampPendingWrites()) { putBacks += 1 }
        }

        let early = order == .writtenSince ? nil : try save()
        if order == .recordedFirst {
            gate.finish()
            await early?.value
        }
        #expect(saves.writingIDs.contains(id) == (order == .stillKept || order == .stillKeptForAnotherEditor))
        var recovery: LampWritingRecovery?
        _ = try await model.saveHeldWriting(
            talk("After"), heldAt: original.lastModified, editor: editor,
            onRecovery: { recovery = $0 }, mayPutBack: { true })
        let new = try #require(recovery?.writing.id)
        defer { editor.release(new) }
        try #require(new != id)
        let late = order == .writtenSince ? try save() : nil
        #expect(try documents.documents(writingID: id).map(\.text) == (order.goesWithTheRecovery ? [] : ["Edited"]))
        #expect(try documents.documents(writingID: new).map(\.text) == (order.goesWithTheRecovery ? ["Edited"] : []))
        editor.release(id)
        gate.finish()
        await early?.value
        await late?.value
        #expect(!saves.writingIDs.contains(id))
        // Nothing is asked for a document that has gone to the copy.
        #expect(putBacks == (order == .stillKept ? 0 : 1))
        for _ in 0..<2 { try #require(await h.controller.sync(library: h.library)) }
        #expect(try documents.documents(writingID: id).isEmpty)
        #expect(try documents.documents(writingID: new).map(\.text) == ["Edited"])
        #expect(try await h.library.personalDevotionals().map(\.id) == [new])
        #expect(try h.library.sweepRows().awaiting.isEmpty)
        #expect(try String(contentsOf: h.contextFile("Letter.txt", in: new), encoding: .utf8) == "A source")
    }
    #endif

    private func deck(of editor: Editor, id: String? = nil) throws -> URL {
        var deck = LampPresentationDeck(title: "Altar", slides: [
            .init(layout: .scripture, blocks: [.init(kind: .title, text: "Altar")]),
        ])
        deck.source = .init(kind: .writing, id: id ?? editor.id)
        let url = try LampPresentationDeckStore(rootURL: editor.root).save(deck)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: url.path)
        return url
    }

    /// Which sweeps every deleted writing's decks.
    private func deleteAnother(in editor: Editor) async throws {
        let other = try await editor.model.savePersonalDevotional(LampDevotional(
            id: "other-\(UUID().uuidString)", moduleID: LampPersonalModule.writing.id,
            moduleName: LampPersonalModule.writing.name, title: "Other", content: "Other."))
        try await editor.model.deletePersonalDevotional(id: other.id)
    }

    /// Deleting another writing sweeps every deleted writing's decks.
    @Test func aDeleteElsewhereInTheLibraryLeavesTheDecksOfASaveStillToBeRecorded() async throws {
        try await withEditor { editor in
            let url = try deck(of: editor)
            // Only the save is left to say its files are needed.
            editor.hold.release()
            try await editor.deleteElsewhere()
            let nowhere = LampDocumentSaver.person(
                writingID: editor.id, inLibraryAt: editor.root.appendingPathComponent("none"), waitingUpTo: 0)
            let outcome = try #require(try LampWritingDocumentStore(
                rootURL: LampWritingWorkspace.root(libraryRootURL: editor.root)
            ).write(Data("Edited".utf8), writingID: editor.id, name: "notes.md", replacing: nil, savedBy: nowhere))
            let saves = UnrecordedDocumentSaves.shared
            await saves.take(outcome, for: editor.id, writes: LampPendingWrites()) {}?.value
            defer { saves.take(.recorded(.kept), for: editor.id) {} }
            try await deleteAnother(in: editor)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    // MARK: - The editor itself

    #if DEBUG
    /// A writing and a document beside it, open in a window kept off screen.
    @MainActor private final class OpenEditor {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let temporary = TemporaryDefaults("lamp.docsave.")
        let id = UUID().uuidString
        let model: LibraryModel
        let chrome = WritingEditorChrome()
        let notes: URL
        private(set) var controls: LampMeasure.EditorControls?
        private let window: NSWindow
        private var host: NSHostingController<AnyView>!

        var library: LampLibrary { model.library }
        var isHeld: Bool { WritingChatTurns.isHeld(id) }

        init(module: String = LampPersonalModule.writing.id, footnotes: String? = nil) async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            // A file where the visual editor's folder must go, so it opens as Markdown.
            try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
            let library = LampLibrary(rootURL: root)
            model = LibraryModel(library: library, defaults: temporary.defaults,
                                 agentApplicationSupportURL: root.appendingPathComponent("Support", isDirectory: true))
            notes = LampWritingWorkspace.url(libraryRootURL: root, writingID: id).appendingPathComponent("Notes.txt")
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            if module != LampPersonalModule.writing.id {
                _ = try await library.createEditableModule(
                    kind: .devotional, name: "Study", id: module, renamedAt: 1_000)
            }
            try await LampLibrary.$fixedMilliseconds.withValue(WritingDocumentSaveTests.written) { [id] in
                _ = try await library.savePersonalDevotional(LampDevotional(
                    id: id, moduleID: module, moduleName: "Study", title: "Altar", content: "Its body.",
                    footnotes: footnotes, isEditable: true))
            }
            try FileManager.default.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Plain notes".utf8).write(to: notes)
            await model.refreshNow()

            let recording = WritingOpenTally.Recording()
            model.writings.summaries.testRecording = recording
            recording.editorAppeared = { [weak self] in self?.controls = $0 }
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            host = NSHostingController(rootView: AnyView(DevotionalEditorView(
                request: DevotionalEditorRequest(devotionalID: id), model: model
            ).environmentObject(model).environment(chrome).defaultAppStorage(temporary.defaults)))
            window.contentViewController = host
            window.showOffScreen()
            try await waitUntil { self.isHeld && self.controls?.documentIDs().isEmpty == false }
            try await waitUntil { self.field("Its body.") != nil }
        }

        func waitUntil(_ condition: () async throws -> Bool) async throws {
            while try await !condition() {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        func field(_ start: String) -> MeasuredTextView? {
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            return views(host.view).compactMap { $0 as? MeasuredTextView }.first { $0.string.hasPrefix(start) }
        }

        func type(_ words: String, after start: String) async throws {
            try await waitUntil { self.field(start) != nil }
            let text = try #require(field(start))
            text.insertText(words, replacementRange: NSRange(location: (text.string as NSString).length, length: 0))
        }

        func showNotes() throws {
            let controls = try #require(controls)
            controls.select(try #require(controls.documentIDs().first))
        }

        func close() async throws {
            window.contentViewController = nil
            try await waitUntil { !self.isHeld }
        }

        /// The words kept outside the library, by document.
        func copies(of path: String, in writing: String? = nil) async throws -> [String] {
            var words: [String] = []
            for copy in await WorkspaceRecoveryFiles.orphanedCopies(
                under: model.writingRecoveryRoot, existingWritingIDs: [], report: { Issue.record("\($0)") }
            ) where copy.resolvedDocumentPath == path {
                #expect(copy.writingID == writing ?? id)
                words.append(try await copy.load().afterMarkdown)
            }
            return words.sorted()
        }

        /// What sync would carry of this writing's history.
        func history() -> [String] {
            let folder = notes.deletingLastPathComponent().appendingPathComponent(".lamp/revisions")
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }

        func remove() {
            model.writings.summaries.testRecording?.editorAppeared = nil
            window.contentViewController = nil
            window.close()
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static let prose = DevotionalAgentRevisionStore.primaryDocumentPath

    /// Typed in the window, with the writing's own text left alone.
    @Test(.timeLimit(.minutes(1))) func typingInAnOpenDocumentBringsItsWritingBack() async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let (library, id) = (editor.library, editor.id)
        try editor.showNotes()
        try await editor.waitUntil { editor.field("Plain notes") != nil }

        var ledger = LampPersonalDeletionLedger()
        ledger.set(.init(deletedAt: Self.written + 1_000), kind: .devotional, key: id)
        try await library.mergePersonalDeletionLedger(ledger)
        try await library.applyPersonalDeletionLedger()
        try #require(try await library.personalDevotional(id: id) == nil)

        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { try String(contentsOf: editor.notes, encoding: .utf8) == "Plain notes, and more" }
        try await editor.waitUntil { try await library.personalDevotional(id: id) != nil }
        #expect(try await library.personalDevotional(id: id)?.content == "Its body.")
        try await editor.close()
        #expect(try await editor.copies(of: Self.prose) == [])
    }

    private static let footnote = "[^1]: Its note"
    /// All that is left of the writing once its row has gone.
    private static let whole = "Altar\n\nIts body.\n\n[^1]: Its note"

    private static func writing(_ id: String, _ content: String) -> LampDevotional {
        LampDevotional(id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
                       title: "Altar", content: content, lastModified: Date(), isEditable: true)
    }

    /// As a deletion made on another device leaves it, with its editor open.
    private static func deleteElsewhere(_ editor: OpenEditor) async throws {
        var ledger = LampPersonalDeletionLedger()
        ledger.set(.init(deletedAt: written + 1_000), kind: .devotional, key: editor.id)
        try await editor.library.mergePersonalDeletionLedger(ledger)
        try await editor.library.applyPersonalDeletionLedger()
        try #require(try await editor.library.personalDevotional(id: editor.id) == nil)
    }

    enum PutBackEnds: CaseIterable {
        case never, bySaving, asTheEditorCloses, storedAgain, storedOlder, storedNewer, storedNewerAsItSaves, deletedHere
    }

    /// The prose is as it was last saved, but its row has gone, and the save
    /// a document asks for fails. Until something settles it the writing is
    /// not stored, and as the editor closes it is all kept.
    @Test(.timeLimit(.minutes(1)), arguments: PutBackEnds.allCases)
    func aPutBackThatFailsIsStillOwed(_ ends: PutBackEnds) async throws {
        let editor = try await OpenEditor(footnotes: Self.footnote)
        defer { editor.remove() }
        let (library, model, id) = (editor.library, editor.model, editor.id)
        let database = try DatabaseQueue(path: LampLibrary.userDatabaseURL(inLibraryAt: editor.root).path)
        let row = try #require(try await database.read { try Row.fetchOne($0, sql: "SELECT * FROM personal_devotionals") })
        try await Self.deleteElsewhere(editor)
        // Only a row the list knew had gone is listed again. The rest settle
        // it with nothing said of the row.
        if ends == .storedAgain || ends == .storedOlder { await model.refreshNow() }
        var tries = 0, fails = true
        model.testHeldSave = {
            tries += 1
            if fails { throw CocoaError(.fileWriteOutOfSpace) }
            return nil
        }
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { tries == 1 }
        #expect(await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared") != nil)
        #expect(tries == 2, "sharing tries again")
        try #require(try await library.personalDevotional(id: id) == nil)

        switch ends {
        case .never: break
        case .bySaving:
            fails = false
            editor.controls?.select(nil)
            editor.controls?.save()
            try await editor.waitUntil { try await library.personalDevotional(id: id) != nil }
            #expect(await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared") == nil)
            #expect(tries == 3)
        case .asTheEditorCloses: fails = false
        case .storedNewerAsItSaves:
            model.testHeldSave = {
                tries += 1
                _ = try await library.savePersonalDevotional(Self.writing(id, "Their body."))
                await model.refreshNow()
                return .newer
            }
            editor.controls?.select(nil)
            editor.controls?.save()
            try await editor.waitUntil { editor.field("Their body.") != nil }
        case .storedAgain, .storedOlder, .storedNewer:
            fails = ends != .storedOlder
            try await database.write { db in
                try db.execute(
                    sql: "INSERT INTO personal_devotionals (\(row.columnNames.joined(separator: ", "))) "
                        + "VALUES (\(databaseQuestionMarks(count: row.count)))",
                    arguments: StatementArguments(row.databaseValues))
                // From a device that never had this one's last save.
                if ends == .storedOlder {
                    try db.execute(sql: "UPDATE personal_devotionals SET content = 'Older.', last_modified = last_modified - 1000")
                }
            }
            if ends == .storedNewer {
                _ = try await library.savePersonalDevotional(Self.writing(id, "Their body."))
            }
            await model.refreshNow()
            if ends == .storedNewer {
                editor.controls?.select(nil)
                try await editor.waitUntil { editor.field("Their body.") != nil }
            }
            #expect(await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared") == nil)
            #expect(tries == (ends == .storedOlder ? 3 : 2))
        case .deletedHere:
            try await library.deletePersonalDevotional(id: id)
            fails = false
            editor.controls?.select(nil)
            editor.controls?.save()
            try await editor.waitUntil { tries == 3 }
        }
        try await editor.close()
        #expect(try await editor.copies(of: Self.prose) == (ends == .never ? [Self.whole] : []))
        // One row at most: a copy of nothing typed would be another writing.
        let stored = try await library.personalDevotionals()
        switch ends {
        case .never, .deletedHere: #expect(stored.isEmpty)
        case .storedNewer, .storedNewerAsItSaves: #expect(stored.map(\.content) == ["Their body."])
        case .bySaving, .asTheEditorCloses, .storedAgain, .storedOlder:
            #expect(stored.map(\.content) == ["Its body."] && stored.first?.footnotes == Self.footnote)
        }
    }

    /// A save already going can have finished with the library before the
    /// writing went, so its landing says nothing of the row.
    @Test(.timeLimit(.minutes(1))) func aSaveAlreadyGoingDoesNotMeetAPutBack() async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let (model, id) = (editor.model, editor.id)
        var tries = 0, asked = false
        model.testHeldSave = {
            tries += 1
            guard tries == 1 else { throw CocoaError(.fileWriteOutOfSpace) }
            while !asked { try await Task.sleep(for: .milliseconds(25)) }
            return .saved(Self.writing(id, "Its body. And more."), putBack: false)
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { tries == 1 }
        try await Self.deleteElsewhere(editor)
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        // Written and answered for in one turn of the main thread.
        try await editor.waitUntil { try String(contentsOf: editor.notes, encoding: .utf8) == "Plain notes, and more" }
        asked = true
        try await editor.waitUntil { tries == 2 }
        try await editor.close()
        #expect(try await editor.copies(of: Self.prose) == ["Altar\n\nIts body. And more."])
    }

    /// The library answers for a document only once nothing is left to put
    /// its writing back, so the prose is kept before that. Quitting leaves
    /// the editor where it is, and nothing follows it.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func proseIsKeptWhereADocumentsSaveIsStillToBeRecorded(quitting: Bool) async throws {
        let editor = try await OpenEditor(footnotes: Self.footnote)
        defer { editor.remove() }
        let (library, id, saves) = (editor.library, editor.id, UnrecordedDocumentSaves.shared)
        defer { saves.forget([id]) }
        try await Self.deleteElsewhere(editor)
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let other = try DatabaseQueue(
            path: LampLibrary.userDatabaseURL(inLibraryAt: editor.root).path, configuration: configuration)
        try await other.writeWithoutTransaction { try $0.execute(sql: "BEGIN IMMEDIATE") }
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { saves.writingIDs.contains(id) }
        if quitting {
            editor.controls?.quit()
            try await editor.waitUntil { try await !editor.copies(of: Self.prose).isEmpty }
        } else {
            try await editor.close()
        }
        #expect(try await editor.copies(of: Self.prose) == [Self.whole])
        try #require(saves.writingIDs.contains(id))
        try await other.writeWithoutTransaction { try $0.execute(sql: "ROLLBACK") }
        await saves.retry(id)
        #expect(!saves.writingIDs.contains(id))
        if quitting {
            // Still open after all, so it can be put back.
            try await editor.waitUntil { try await library.personalDevotional(id: id) != nil }
            try await editor.close()
        } else {
            #expect(try await library.personalDevotionals().isEmpty)
        }
        #expect(try await editor.copies(of: Self.prose) == [Self.whole])
    }

    /// `asANewerCopy`: a save is told of a newer copy while the row of the
    /// module that has gone is still listed, so keeping the edits finds no
    /// module, each time it is tried. `notAtAll`: every save simply fails.
    enum Refused: CaseIterable { case itsModuleDeletedHere, deletedHere, asANewerCopy, notAtAll }

    /// Typed in the window, where nothing can save it: most often because
    /// another process deleted the writing on this Mac. The words stay on
    /// screen, and are kept as a recovery copy as the editor closes, on this
    /// Mac alone.
    @Test(.timeLimit(.minutes(1)), arguments: Refused.allCases)
    func typingNoSaveTakesIsKeptAsARecoveryCopy(_ how: Refused) async throws {
        let inItsOwnModule = how == .itsModuleDeletedHere || how == .asANewerCopy
        let editor = try await OpenEditor(module: inItsOwnModule ? "study" : LampPersonalModule.writing.id)
        defer { editor.remove() }
        let (library, model, id) = (editor.library, editor.model, editor.id)
        switch how {
        case .deletedHere: try await library.deletePersonalDevotional(id: id)
        case .itsModuleDeletedHere, .asANewerCopy: try await library.deleteEditableModule(id: "study")
        case .notAtAll: break
        }
        try #require(model.devotionals.map(\.id) == [id], "the list was read again")
        var saves = 0
        if how == .asANewerCopy || how == .notAtAll {
            model.testHeldSave = {
                saves += 1
                if how == .notAtAll { throw CocoaError(.fileWriteOutOfSpace) }
                // Far more than an editor open and closed once can ask for.
                guard saves < 20 else { Issue.record("saving went round again"); return .deletedHere }
                return .newer
            }
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil {
            switch how {
            case .asANewerCopy: saves >= 2
            case .notAtAll: saves >= 1
            case .deletedHere, .itsModuleDeletedHere: model.devotionals.isEmpty
            }
        }
        let refusal = await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared")
        if how == .asANewerCopy || how == .notAtAll { #expect(saves < 20 && refusal != nil) }
        else { #expect(refusal?.contains("This writing was deleted on this Mac.") == true) }
        #expect(editor.field("Its body.")?.string == "Its body. And more.")
        let history = editor.history()

        try await editor.close()
        #expect(try await editor.copies(of: Self.prose) == ["Altar\n\nIts body. And more."])
        #expect(editor.history() == history, "sync would carry it")
        #expect(try await library.personalDevotionals().map(\.content) == (how == .notAtAll ? ["Its body."] : []))
        #expect(model.writingRecoveries.textForQuit == nil)
    }

    /// A key can come in a document as the editor goes over to a recovered
    /// copy, before its text view is drawn again. The words are kept as a
    /// recovery copy of the new writing, and the file, which moves to it, is
    /// left as it was. Without a key there is no such copy.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func wordsTypedInADocumentAsTheEditorFollowsARecoveryAreKept(typed: Bool) async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        let model = editor.model, recording = try #require(model.writings.summaries.testRecording)
        var saving = false, goesOn = false
        model.testHeldSave = {
            saving = true
            while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
            return nil
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saving }
        try editor.showNotes()
        try await editor.waitUntil { editor.field("Plain notes") != nil }
        try #require(try await editor.library.removeEditableModuleDeletedElsewhere(
            id: "study", kind: .devotional, ifUnchangedSince: nil))
        var recovered = false
        recording.recovered = {
            recovered = true
            guard typed, let text = editor.field("Plain notes") else { return }
            text.insertText(", typed late", replacementRange: NSRange(location: (text.string as NSString).length, length: 0))
        }
        goesOn = true
        try await editor.waitUntil { recovered && editor.field("Its body. And more.") != nil }
        let new = try #require(try await editor.library.personalDevotionals().first)
        #expect(new.id != editor.id && new.content == "Its body. And more.")

        try await editor.close()
        try await editor.waitUntil { !WritingChatTurns.isHeld(new.id) }
        #expect(try await editor.copies(of: "Notes.txt", in: new.id) == (typed ? ["Plain notes, typed late"] : []))
        #expect(model.writingRecoveries.textForQuit == nil)
        // Whichever folder has it by now, and the old one is given nothing.
        let moved = LampWritingWorkspace.url(libraryRootURL: editor.root, writingID: new.id).appendingPathComponent("Notes.txt")
        let files = [editor.notes, moved].compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        #expect(files == ["Plain notes"])
    }

    /// Asked for during a save, one more follows it, unless that one held it
    /// all. No autosave comes after a save that failed.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aSaveAskedForDuringAnotherFollowsIt(failing: Bool) async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let recording = try #require(editor.model.writings.summaries.testRecording)
        var saves = 0, goesOn = false
        editor.model.testHeldSave = {
            saves += 1
            while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
            if failing, saves == 1 { throw CocoaError(.fileWriteOutOfSpace) }
            return nil
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saves == 1 && recording.autosavesOver == recording.autosavesBegun }
        for _ in 0..<3 { editor.controls?.save() }
        goesOn = true
        var turns = 0
        try await editor.waitUntil { turns += 1; return turns > 40 }
        #expect(saves == (failing ? 2 : 1))
        #expect(try await editor.library.personalDevotional(id: editor.id)?.content == "Its body. And more.")
    }

    /// The save that follows a recovery is of the new writing, with the words
    /// it has by then.
    @Test(.timeLimit(.minutes(1))) func aSaveAskedForDuringARecoveryIsOfTheNewWriting() async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        let recording = try #require(editor.model.writings.summaries.testRecording)
        var saves = 0, goesOn = false, recovered = false
        editor.model.testHeldSave = {
            saves += 1
            while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
            return nil
        }
        recording.recovered = { recovered = true }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saves == 1 }
        // Only the save asked for can write what is typed from here.
        recording.holdsAutosaves = true
        try await editor.type(" And last.", after: "Its body.")
        editor.controls?.save()
        try #require(try await editor.library.removeEditableModuleDeletedElsewhere(
            id: "study", kind: .devotional, ifUnchangedSince: nil))
        goesOn = true
        try await editor.waitUntil { recovered && recording.autosavesOver == recording.autosavesBegun }
        var turns = 0
        try await editor.waitUntil { turns += 1; return turns > 40 }
        #expect(saves == 2)
        let stored = try await editor.library.personalDevotionals()
        #expect(stored.map(\.content) == ["Its body. And more. And last."])
        #expect(stored.count == 1 && stored.first?.id != editor.id)
    }

    /// As the editor goes over to a recovered copy, its marks and its decks
    /// are still the old writing's: nothing is done to either from here.
    @Test(.timeLimit(.minutes(1)), arguments: ["writing.markAll", "writing.markSelection"])
    func theOldWritingsMarksAndDecksAreLeftAlone(_ row: String) async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        let (id, chrome) = (editor.id, editor.chrome)
        editor.temporary.defaults.set(true, forKey: AIFeatures.key)
        editor.temporary.defaults.set(true, forKey: WritingReviewMarks.key)
        let store = LampWritingReviewStore(rootURL: editor.root)
        try store.save(LampWritingReview(writingID: id).markingAssistantChange(from: "", to: "Its body.", at: Date()))
        let deck = LampPresentationDeck(
            title: "Old", source: .init(kind: .writing, id: id),
            slides: [LampPresentationSlide(layout: .title, blocks: [.init(kind: .title, text: "Old")])])
        try LampPresentationDeckStore(rootURL: editor.root).save(deck)
        try await editor.waitUntil {
            chrome.menuWriting(.review)?.review != nil && chrome.menuWriting(.deck)?.decks.count == 1
        }
        var goesOn = false, saving = false, decks: [String]?
        editor.model.testHeldSave = {
            saving = true
            while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
            return nil
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saving }
        try #require(chrome.menuWriting(.review)?.review != nil)
        try #require(editor.controls?.decks() == [deck.id])
        editor.field("Its body.")?.setSelectedRange(NSRange(location: 0, length: 9))
        try #require(try await editor.library.removeEditableModuleDeletedElsewhere(
            id: "study", kind: .devotional, ifUnchangedSince: nil))
        try store.save(LampWritingReview(writingID: id).markingAssistantChange(from: "", to: "Its body.", at: Date()))
        editor.model.writings.summaries.testRecording?.recovered = {
            #expect(chrome.choose(row))
            // As the deck control asks, before any are looked for again.
            decks = editor.controls?.decks()
        }
        goesOn = true
        try await editor.waitUntil {
            guard let shown = chrome.menuWriting(.deck), !shown.id.isEmpty else { return false }
            return !shown.id.contains(id)
        }
        #expect(decks == [])
        await WritingReviewWork.shared.drained()
        #expect(try !store.review(writingID: id).isEmpty)
    }

    /// Restore answered just as the editor has gone over to a recovered copy
    /// is of the old writing's marks, so nothing is put back in the copy.
    @Test(.timeLimit(.minutes(1))) func anOfferToRestoreIsNotOfTheRecoveredCopy() async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        editor.temporary.defaults.set(true, forKey: AIFeatures.key)
        editor.temporary.defaults.set(true, forKey: WritingReviewMarks.key)
        try LampWritingReviewStore(rootURL: editor.root).save(
            LampWritingReview(writingID: editor.id).markingAssistantChange(from: "Its text.", to: "Its body.", at: Date()))
        try await editor.waitUntil { editor.chrome.menuWriting(.review)?.review?.canRestoreWording == true }
        var goesOn = false, saving = false, refusal: String??
        editor.model.testHeldSave = {
            saving = true
            while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
            return nil
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saving }
        editor.field("Its body.")?.setSelectedRange(NSRange(location: 0, length: 9))
        try await editor.waitUntil {
            if editor.controls?.restore() == nil { _ = editor.chrome.choose("writing.restoreWording") }
            return editor.controls?.restore() != nil
        }
        try #require(try await editor.library.removeEditableModuleDeletedElsewhere(
            id: "study", kind: .devotional, ifUnchangedSince: nil))
        editor.model.writings.summaries.testRecording?.recovered = {
            guard let restore = editor.controls?.restore() else { return }
            restore()
            // Before anything is worked out, which could be done before the
            // copy's own marks are followed.
            refusal = editor.controls?.restoreRefusal()
        }
        goesOn = true
        try await editor.waitUntil { refusal != nil }
        #expect(refusal != .some(nil))
        var turns = 0
        try await editor.waitUntil { turns += 1; return turns > 40 }
        #expect(editor.controls?.text() == "Its body. And more.")
        #expect(try await editor.library.personalDevotionals().map(\.content) == ["Its body. And more."])
    }

    /// The window closes while the save that keeping the edits falls back to
    /// is still going. The hold is kept until it ends, and the words are too.
    @Test(.timeLimit(.minutes(1))) func aSaveStillGoingAsTheEditorClosesIsWaitedFor() async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        try await editor.library.deleteEditableModule(id: "study")
        var saves = 0, closing = false, heldAtItsEnd: Bool?
        editor.model.testHeldSave = {
            saves += 1
            if saves == 1 { return .newer }
            guard saves == 2 else { return .deletedHere }
            while !closing { try await Task.sleep(for: .milliseconds(25)) }
            heldAtItsEnd = await Self.staysHeld(editor)
            return .deletedHere
        }
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil { saves == 2 }
        closing = true
        try await editor.close()
        #expect(heldAtItsEnd == true)
        #expect(try await editor.copies(of: Self.prose) == ["Altar\n\nIts body. And more."])
    }

    /// Long enough for a way out that waits on nothing to give the hold up.
    private static func staysHeld(_ editor: OpenEditor) async -> Bool {
        for _ in 0..<40 where editor.isHeld { try? await Task.sleep(for: .milliseconds(25)) }
        return editor.isHeld
    }

    /// The library answers for a document only as its editor goes, and asks
    /// for the writing. That save is told of a newer copy, and keeping the
    /// edits falls back to one more.
    @Test(.timeLimit(.minutes(1))) func aSaveTheWayOutBeginsIsWaitedFor() async throws {
        let editor = try await OpenEditor(module: "study")
        defer { editor.remove() }
        let (id, saves) = (editor.id, UnrecordedDocumentSaves.shared)
        defer { saves.forget([id]) }
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let other = try DatabaseQueue(
            path: LampLibrary.userDatabaseURL(inLibraryAt: editor.root).path, configuration: configuration)
        try await other.writeWithoutTransaction { db in
            // As a deletion on another device leaves it, with the editor open.
            try LampAbsentWritings.note(db, removing: id, deletedHere: false)
            try db.execute(sql: "DELETE FROM personal_devotionals; DELETE FROM editable_modules; BEGIN IMMEDIATE")
        }
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { saves.writingIDs.contains(id) }
        var after = 0, heldAtItsEnd: Bool?
        editor.model.testHeldSave = {
            guard !saves.writingIDs.contains(id) else { throw CocoaError(.fileWriteOutOfSpace) }
            after += 1
            if after == 1 { return .newer }
            if after == 2 { heldAtItsEnd = await Self.staysHeld(editor) }
            return .deletedHere
        }
        editor.controls?.select(nil)
        try await editor.type(" And more.", after: "Its body.")
        try await editor.waitUntil {
            await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared") != nil
        }
        // Joins its own first retry, and tries once more.
        await saves.retry(id)
        try #require(saves.writingIDs.contains(id))
        try await other.writeWithoutTransaction { try $0.execute(sql: "ROLLBACK") }
        try await editor.close()
        #expect(after >= 2 && heldAtItsEnd == true)
        #expect(try await editor.copies(of: Self.prose) == ["Altar\n\nIts body. And more."])
    }

    /// The save wrote the file, but the file goes with the writing. What it
    /// wrote is kept, and what is typed after it isn't written there.
    @Test(.timeLimit(.minutes(1))) func typingInADocumentOfAWritingDeletedHereIsKept() async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        try editor.showNotes()
        try await editor.waitUntil { editor.field("Plain notes") != nil }
        try await editor.library.deletePersonalDevotional(id: editor.id)
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { try await editor.copies(of: "Notes.txt") == ["Plain notes, and more"] }
        try await editor.type(" again", after: "Plain notes, and more")
        let history = editor.history()
        try await editor.close()
        #expect(try await editor.copies(of: "Notes.txt") == ["Plain notes, and more", "Plain notes, and more again"])
        #expect(try String(contentsOf: editor.notes, encoding: .utf8) == "Plain notes, and more")
        #expect(editor.history() == history, "sync would carry it")
        #expect(try await editor.library.personalDevotionals().isEmpty)
        #expect(editor.model.writingRecoveries.textForQuit == nil)
    }

    /// Runs `body` on the library's actor, which answers nobody meanwhile.
    private static func occupy(_ library: isolated LampLibrary, _ body: () -> Void) { body() }

    /// A document's save is the first to find out, while the list still has
    /// the row. The list being published again, as another writing's save
    /// does, says nothing new. Nothing tries to save the prose after that,
    /// and what is typed in it is kept all the same.
    @Test(.timeLimit(.minutes(1))) func proseTypedOnceItsWritingIsDeletedHereIsKeptWithNoSaveTried() async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let (library, model, id) = (editor.library, editor.model, editor.id)
        var saves = 0
        model.testHeldSave = {
            saves += 1
            return .deletedHere
        }
        try await library.deletePersonalDevotional(id: id)
        let listed = model.devotionals
        try #require(listed.map(\.id) == [id])
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        await withCheckedContinuation { occupied in
            Task.detached {
                await Self.occupy(library) {
                    occupied.resume()
                    gate.wait()
                }
            }
        }
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { try await editor.copies(of: "Notes.txt") == ["Plain notes, and more"] }
        model.writings.changes.send(listed)
        editor.controls?.select(nil)
        try await editor.type(" And more.", after: "Its body.")
        let refusal = await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared")
        #expect(refusal?.contains("This writing was deleted on this Mac.") == true)
        #expect(model.devotionals.map(\.id) == [id])
        gate.signal()
        try await editor.waitUntil { model.devotionals.isEmpty }
        try await editor.close()
        #expect(saves == 0)
        #expect(try await editor.copies(of: Self.prose) == ["Altar\n\nIts body. And more."])
    }

    /// Sync brings the writing back once its row has left the list, so its
    /// editor saves again, beginning with what was typed meanwhile.
    @Test(.timeLimit(.minutes(1))) func aWritingBackAfterItsDeletionHereIsSavedAgain() async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let (library, model, id) = (editor.library, editor.model, editor.id)
        // The row as another device has it, dated as this one last saw it.
        let database = try DatabaseQueue(path: LampLibrary.userDatabaseURL(inLibraryAt: editor.root).path)
        let row = try #require(try await database.read { try Row.fetchOne($0, sql: "SELECT * FROM personal_devotionals") })
        try await library.deletePersonalDevotional(id: id)
        try editor.showNotes()
        try await editor.type(", and more", after: "Plain notes")
        try await editor.waitUntil { model.devotionals.isEmpty }
        editor.controls?.select(nil)
        try await editor.type(" And more.", after: "Its body.")
        let refusal = await WritingChatTurns.stored(id).refusal(title: "Altar", doing: "shared")
        #expect(refusal?.contains("This writing was deleted on this Mac.") == true)
        try await database.write { db in
            try db.execute(
                sql: "INSERT INTO personal_devotionals (\(row.columnNames.joined(separator: ", "))) "
                    + "VALUES (\(databaseQuestionMarks(count: row.count)))",
                arguments: StatementArguments(row.databaseValues))
        }
        await model.refreshNow()
        try await editor.waitUntil { try await library.personalDevotional(id: id)?.content == "Its body. And more." }
        try await editor.close()
        #expect(try await editor.copies(of: Self.prose) == [])
        #expect(try await library.personalDevotionals().map(\.id) == [id])
    }

    /// Making a document can be what finds out. Its file goes with the
    /// writing, so no tab opens on it and the prose is not saved for it.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false], [true, false])
    func noDocumentIsMadeBesideAWritingDeletedHere(known: Bool, fromACopy: Bool) async throws {
        let editor = try await OpenEditor()
        defer { editor.remove() }
        let model = editor.model
        var saves = 0
        model.testHeldSave = {
            saves += 1
            return .deletedHere
        }
        try await editor.library.deletePersonalDevotional(id: editor.id)
        if known {
            try editor.showNotes()
            try await editor.type(", and more", after: "Plain notes")
        } else {
            await model.refreshNow()
        }
        try await editor.waitUntil { model.devotionals.isEmpty }
        let controls = try #require(editor.controls), before = controls.documentIDs()
        var said: String?
        if fromACopy {
            let copy = DevotionalAgentRevision(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "Kept words")
            await WorkspaceRecoverySheet.save(copy, named: "Found", in: controls.recoverySource()) { said = $0 }?.value
        } else {
            said = controls.create("Found")
        }
        #expect(said == "This writing was deleted on this Mac.")
        #expect(controls.documentIDs() == before)
        let file = editor.notes.deletingLastPathComponent().appendingPathComponent("Found.md")
        #expect(FileManager.default.fileExists(atPath: file.path) == !known)
        try await editor.close()
        #expect(saves == 0)
        #expect(try await editor.copies(of: "Found.md") == (fromACopy && !known ? ["Kept words"] : []))
    }
    #endif
}
