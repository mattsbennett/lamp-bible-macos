import Foundation
import os
import SwiftUI
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A controller, a library and a fake server, set up as a reader's Mac on
/// WebDAV with workspace sync on: the whole of a pass, its offloads and the
/// Move, with no network and no keychain.
@MainActor
final class SyncHarness {
    nonisolated static let endpoint = "https://lamp.invalid/dav/"
    nonisolated static let username = "reader"
    nonisolated static let writingID = "advent"

    private let temporary = TemporaryDefaults("lamp-pass-")
    var suite: String { temporary.name }
    var defaults: UserDefaults { temporary.defaults }
    let root: URL
    let library: LampLibrary
    let server: FakeWebDAVServer
    /// Made up per run, so no password is ever written in a test.
    nonisolated static let password = UUID().uuidString
    let passwords = FakeSyncPasswords()
    private(set) var controller: LibrarySyncController!

    /// `server`: another harness's, for a second Mac on the same library.
    init(
        workspaceSync: Bool = true, username: String = SyncHarness.username,
        password: String? = SyncHarness.password, server: FakeWebDAVServer = FakeWebDAVServer(),
        makeFolderStore: @escaping (URL) -> any LampSyncRemoteStore = { LampSyncDirectoryStore(root: $0) },
        trash: LampSyncWorkspaceGate.Trash? = nil
    ) throws {
        self.server = server
        let defaults = temporary.defaults
        defaults.set(LibrarySyncController.Provider.webDAV.rawValue, forKey: "sync.provider")
        defaults.set(Self.endpoint, forKey: "sync.webdav.endpoint")
        defaults.set(username, forKey: "sync.webdav.username")
        passwords.password = password
        // Set, not resolved: for a library with no pass yet the controller
        // would resolve it off.
        defaults.set(workspaceSync, forKey: WorkspaceFilesSync.key)
        // Resolved once: the offload's keys are by standardized path, and the
        // temporary folder is reached through a link.
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("lamp-pass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = LibraryModel.makeLibrary(rootURL: root, bundledModulesArchiveURL: nil)
        // An offload needs the volume's file identities, and the sweep must
        // stay out of a test that has not asked for it.
        try #require(LampSyncIdentityTrust.trustsIdentity(ofVolumeAt: root))
        try #require(WorkspaceSourceOffload.After.chosen(in: defaults) == .never)
        _ = LampSyncRequest.takePending()
        let server = server
        controller = LibrarySyncController(
            defaults: defaults,
            passwords: passwords.seam,
            makeWebDAVStore: { server.store(at: $0, credentials: $1) },
            makeFolderStore: makeFolderStore, trash: trash
        )
    }

    /// Points sync at another address with the password typed again for it,
    /// as a reader does: the saved one goes to no other server.
    func signIn(at address: String, on other: LibrarySyncController? = nil) {
        let controller = other ?? controller!
        controller.typedEndpoint = address
        #expect(controller.updateWebDAVPassword(Self.password))
    }

    /// As a pass leaves a file it sent or took: the server and this Mac have
    /// shared it, so a deletion there is of the one here.
    func noteShared(_ path: String) throws {
        var records = LampSyncFileRecords.load(fromLibraryAt: root)
        records.recordInstall(path, in: Self.source, revision: "\"shared\"", digest: nil)
        try records.save(toLibraryAt: root)
    }

    /// Runs `change` on the main actor as the `n`th source read-back starts,
    /// before the server answers it.
    func onReadBack(_ n: Int, _ change: @escaping @MainActor @Sendable () async -> Void) {
        let count = Counter()
        server.onRequest { request in
            guard request.isAReadBack, count.next() == n else { return }
            await change()
        }
    }

    /// Runs `change` on the main actor as the pass gathers: part way through
    /// the bundle pass, after the pass's store was made and its settings
    /// read. (The layout check reads the bundle before the pass begins.)
    func duringThePass(_ change: @escaping @MainActor @Sendable () async -> Void) {
        let count = Counter()
        server.onRequest { request in
            guard request.method == .list, request.path == "Notes", count.next() == 1 else { return }
            await change()
        }
    }

    /// The source this Mac's records name, for a lock written by hand.
    static var source: String {
        LampSyncFileRecords.webDAVSource(URL(string: endpoint)!)
    }

    func tearDown() {
        server.onRequest(nil)
        _ = LampSyncRequest.takePending()
        temporary.remove()
        try? FileManager.default.removeItem(at: root)
    }

    var workspace: URL { workspace(Self.writingID) }

    func workspace(_ writingID: String) -> URL {
        // Named as the app names it: the sweep finds a writing's workspace
        // by that name.
        root.appendingPathComponent(
            "AgentWorkspaces/Writing/\(LampWritingWorkspaceLayout.directoryName(for: writingID))",
            isDirectory: true
        )
    }

    /// Adds a source to a writing's workspace, as the pane's Add does.
    @discardableResult
    func attach(
        _ name: String, _ bytes: String, to writingID: String = SyncHarness.writingID, tags: [String] = []
    ) async throws -> URL {
        let original = root.appendingPathComponent("originals-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(
            at: original.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(bytes.utf8).write(to: original)
        if !tags.isEmpty { try (original as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }
        let workspace = workspace(writingID)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let root = root
        let added = try await WorkspaceContextFileStore.addContextItem(
            from: original, to: workspace, libraryRootURL: root
        )
        return try #require(added)
    }

    /// A source this Mac holds that the server holds too, and has listed:
    /// one pass uploads it, the next lists it.
    @discardableResult
    func sourceOnTheServer(_ name: String, _ bytes: String, in writingID: String = SyncHarness.writingID) async throws -> URL {
        let file = try await attach(name, bytes, to: writingID)
        #expect(await controller.sync(library: library), "the pass that uploads it")
        #expect(await controller.sync(library: library), "the pass that lists it")
        return file
    }

    func request(_ name: String, in writingID: String = SyncHarness.writingID) async throws {
        try await WorkspaceContextFileStore.queueOffload(relativePath: name, in: workspace(writingID))
    }

    func contextFile(_ name: String, in writingID: String = SyncHarness.writingID) -> URL {
        workspace(writingID).appendingPathComponent("context/\(name)")
    }

    func isHere(_ name: String, in writingID: String = SyncHarness.writingID) -> Bool {
        FileManager.default.fileExists(atPath: contextFile(name, in: writingID).path)
    }

    func leaving(in writingID: String = SyncHarness.writingID) async -> [String] {
        await LampWorkspaceSync.leavingSourceNames(in: workspace(writingID)).sorted()
    }

    /// The path a source of `writingID` is published at.
    func serverPath(of name: String) -> String? {
        server.paths.first { $0.lowercased().hasSuffix("/context/\(name.lowercased())") }
    }

    /// The refusal said in a writing's pane.
    func refusal(in writingID: String = SyncHarness.writingID) -> String? {
        // By suffix: the library lists its workspaces by a path that may or
        // may not go through the temporary folder's link.
        let folder = LampWritingWorkspaceLayout.directoryName(for: writingID)
        return controller.offloadRefusals.first { $0.key.hasSuffix("/AgentWorkspaces/Writing/\(folder)") }?.value
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Suite(.serialized, .withoutOthersChats)
@MainActor
struct LibrarySyncControllerPassTests {
    @Test(arguments: [false, true])
    func heldWritingAfterRescuingPass(copyAlreadyOpen: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        func draft(_ text: String) -> LampDevotional {
            LampDevotional(id: id, moduleID: "talks", moduleName: "Talks", title: "Dawn", content: text)
        }
        let original = try await LampLibrary.$fixedMilliseconds.withValue(20_500) {
            _ = try await h.library.createEditableModule(kind: .devotional, name: "Talks", id: "talks", renamedAt: 1_000)
            return try await h.library.savePersonalDevotional(draft("Before"))
        }
        await model.refreshNow()
        let editor = WritingEditorClaim()
        defer { editor.release(id) }
        try #require(editor.claim(id))
        let documents = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: h.root))
        try documents.write(Data("Opening".utf8), writingID: id, name: "Outline.md", replacing: nil)
        try h.noteShared("Writing/talks.lamp")
        let manifest = try LampSyncLibraryManifest().removing("Writing/talks.lamp", at: 30_000, revision: nil)
        h.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        try #require(await h.controller.sync(library: h.library))
        let rescued = try #require(h.controller.rescueNotice?.writingIDs.first)
        await model.refreshNow()
        try #require(try documents.documents(writingID: id).first?.text == "Opening")
        let other = WritingEditorClaim()
        defer {
            editor.cancelReservation()
            other.release(rescued)
        }
        if copyAlreadyOpen { try #require(other.claim(rescued)) }
        var recovery: LampWritingRecovery?
        let result = try await model.saveHeldWriting(
            draft("After"), heldAt: original.lastModified, editor: editor,
            onRecovery: { recovery = $0 }, mayPutBack: { true })
        let saved = try #require(recovery?.writing)
        defer { editor.release(saved.id) }
        #expect(result == .saved(saved, putBack: true))
        #expect(saved.content == "After")
        #expect(try documents.documents(writingID: saved.id).first?.text == "Opening")
        #expect(try documents.documents(writingID: id).isEmpty)
        #expect(OpenWritingEditors.isOpen(id))
        // Show cannot take the destination between publishing the list and
        // the editor switching ID, even if its page is still reporting typing.
        #expect(!other.claim(saved.id))
        editor.release(id)
        #expect(editor.claim(saved.id))
        #expect(recovery?.updatingLinks(in: "After and more") == "After and more")
        if copyAlreadyOpen {
            #expect(saved.id != rescued && recovery?.destination == .besideRescuedCopy)
            #expect(try await h.library.personalDevotional(id: rescued)?.content == "Before")
            #expect(Set(model.devotionals.map(\.id)) == [rescued, saved.id])
            #expect(model.startedWritingMessage?.contains("beside the rescued copy") == true)
        } else {
            #expect(saved.id == rescued && recovery?.destination == .rescuedCopy)
            #expect(model.devotionals == [saved])
            #expect(try await h.library.personalDevotionals() == [saved])
            #expect(model.startedWritingMessage == "Talks was deleted. Your edits were saved in the rescued copy of “Dawn” in My Writing.")
        }
        #expect(model.writingsPutBack[LampExactID(saved.id)]?.message == model.startedWritingMessage)
    }

    /// Neither the editor nor a reply still running in the old folder holds
    /// up the copy, and the original stays for them.
    /// With the rescued copy open in another window, the edit is saved
    /// beside it under an ID of its own.
    @Test(arguments: [false, true])
    func aRecoveredWritingHasItsChatAtOnceAndItsSourcesAfterASync(openElsewhere: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = UUID().uuidString, editor = WritingEditorClaim()
        defer { editor.release(id) }
        let talk = { LampDevotional(id: id, moduleID: "talks", moduleName: "Talks", title: "Dawn", content: $0) }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let original = try await LampLibrary.$fixedMilliseconds.withValue(20_500) {
            _ = try await h.library.createEditableModule(kind: .devotional, name: "Talks", id: "talks", renamedAt: 1_000)
            return try await h.library.savePersonalDevotional(talk("Before"))
        }
        await model.refreshNow()
        try #require(editor.claim(id))
        _ = try await h.attach("Letter.txt", "A source", to: id)
        let turn = UUID(), date = Date(timeIntervalSince1970: 10)
        let events: [AgentChatTranscript.Event] = [
            .init(turn: turn, date: date, kind: "said", role: .user, text: "A question"),
            .init(turn: turn, date: date.addingTimeInterval(1), kind: "said", role: .assistant, text: "An answer"),
        ]
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(
                conversationID: UUID(), startedAt: date,
                messages: AgentChatTranscript.messages(from: events), events: events
            ),
            providerID: AIProviderCLI.claude.rawValue, in: h.workspace(id)
        )
        WritingActivity.identify(h.workspace(id), as: id)
        KeptAgentChats.beginTurn(in: h.workspace(id))
        defer { KeptAgentChats.endTurn(in: h.workspace(id)) }
        try h.noteShared("Writing/talks.lamp")
        let manifest = try LampSyncLibraryManifest().removing("Writing/talks.lamp", at: 30_000, revision: nil)
        h.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        try #require(await h.controller.sync(library: h.library))
        await model.refreshNow()
        let rescued = try #require(h.controller.rescueNotice?.writingIDs.first)
        let otherEditor = WritingEditorClaim()
        defer { otherEditor.release(rescued) }
        if openElsewhere { try #require(otherEditor.claim(rescued)) }

        var recovery: LampWritingRecovery?
        // While the files are copied, no other window can open the writing.
        let open = OSAllocatedUnfairLock(initialState: [Set<String>]())
        _ = try await LampWorkspaceCopies.$afterPlacing.withValue({ _ in
            let ids = DispatchQueue.main.sync { MainActor.assumeIsolated { WritingActivity.inUse() ?? [] } }
            open.withLock { $0.append(ids) }
        }) {
            try await model.saveHeldWriting(
                talk("After"), heldAt: original.lastModified, editor: editor,
                onRecovery: { recovery = $0 }, mayPutBack: { true })
        }
        let new = try #require(recovery?.writing.id)
        #expect((new == rescued) == !openElsewhere)
        defer {
            editor.cancelReservation()
            editor.release(new)
        }
        let claims = open.withLock { $0 }
        #expect(!claims.isEmpty && claims.allSatisfy { $0.contains(new) })
        let chat = NativeAgentChatModel(provider: .claude, workspace: h.workspace(new), mode: .writing)
        chat.load()
        #expect(chat.messages.map(\.text) == ["A question", "An answer"])
        try #require(await h.controller.sync(library: h.library))
        chat.reloadIfChangedOnDisk()
        #expect(chat.messages.map(\.text) == ["A question", "An answer"])
        for folder in [id, new] {
            #expect(try String(contentsOf: h.contextFile("Letter.txt", in: folder), encoding: .utf8) == "A source")
        }
    }

    @Test func rescueNoticesSurviveLaunchUntilDismissedOneAtATime() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let library = h.library
        let verse = 43_001_001
        try await LampLibrary.$fixedMilliseconds.withValue(20_000) {
            _ = try await library.createEditableModule(kind: .notes, name: "Study", id: "study", renamedAt: 1_000)
            try await library.setPersonalVerseNote(reference: verse, content: "Earlier")
            try await library.setPersonalVerseNote(reference: verse, moduleID: "study", content: "Later")
        }
        try h.noteShared("Notes/study.lamp")
        let manifest = try LampSyncLibraryManifest()
            .removing("Notes/study.lamp", at: 30_000, revision: nil)
        h.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        try #require(await h.controller.sync(library: library))
        try #require(h.controller.rescueNotice?.moduleName == "Study")

        // A second rescue committed before relaunch. Go straight to removal
        // to simulate losing a picture after the export was gathered.
        _ = try await library.createEditableModule(kind: .devotional, name: "Talks", id: "talks", renamedAt: 1_000)
        _ = try await library.savePersonalDevotional(LampDevotional(
            id: "old", moduleID: "talks", moduleName: "Talks", title: "Dawn",
            content: "Lost ![Sun](lamp-media://old/sun.jpg)"))
        _ = try await h.attach("Outline.txt", "Opening", to: "old")
        try #require(try await library.removeEditableModuleDeletedElsewhere(
            id: "talks", kind: .devotional, ifUnchangedSince: nil))
        let pending = try await library.pendingRescueNotices()
        try #require(pending.count == 2)
        #expect(h.controller.rescueNotice == pending.first)
        let reopened = LibrarySyncController(defaults: h.defaults, passwords: h.passwords.seam)
        await reopened.readRescueNotices(library: library)
        for notice in pending {
            try #require(reopened.rescueNotice == notice)
            #expect(try await library.pendingRescueNotices().first == notice)
            let message = RescueNoticeBanner.message(notice)
            if notice.kind == .notes {
                #expect(notice.noteReferences == [verse])
                #expect(message.contains("“Study”") && message.contains("1 note") && message.contains("My Notes"))
                #expect(message.contains("under an existing note") && !message.contains("documents"))
            } else {
                #expect(notice.writingIDs.count == 1)
                #expect(message.contains("“Talks”") && message.contains("“Dawn”") && message.contains("My Writing"))
                // One kept from a Lamp that left them says nothing of it.
                let earlier = LampRescueNotice(
                    id: notice.id, moduleName: notice.moduleName, kind: notice.kind, noteCount: notice.noteCount,
                    writingTitles: notice.writingTitles, appended: notice.appended, droppedPictures: notice.droppedPictures,
                    destinations: .init(noteReferences: [], writingIDs: notice.writingIDs, workspaceStayedUnderOldID: true))
                #expect(RescueNoticeBanner.message(earlier) == message)
                #expect(message.contains("pictures could not be kept"))
            }
            #if DEBUG
            if let path = ProcessInfo.processInfo.environment["LAMP_RESCUE_CAPTURES"] {
                let model = LibraryModel(library: library, defaults: h.defaults, agentApplicationSupportURL: nil)
                if notice.kind == .notes {
                    _ = try await library.install(from: ModuleMediaFixture.translation(id: "ONE", in: h.root))
                }
                await model.refreshNow()
                let view = RescueNoticeBanner(showNote: { _ in }, showWriting: { _ in })
                    .environmentObject(model).environmentObject(reopened).defaultAppStorage(h.defaults)
                    .background(.bar)
                    .frame(maxHeight: .infinity, alignment: .top)
                let url = URL(fileURLWithPath: path).appendingPathComponent("\(notice.moduleName).png")
                try await EditableModuleListsTests().capture(view, size: CGSize(width: 780, height: 145),
                                                             dark: notice.kind == .notes, to: url)
            }
            #endif
            await reopened.dismissRescueNotice(id: notice.id, library: library)
            #expect(try await !library.pendingRescueNotices().contains(notice))
        }
        await reopened.readRescueNotices(library: library)
        #expect(reopened.rescueNotice == nil)
        #expect(try await library.pendingRescueNotices().isEmpty)
    }

    /// A presentation changed on two Macs is said on its own, and stays said
    /// through later passes and a relaunch until it is dismissed.
    @Test func aKeptPresentationIsSaidUntilDismissed() async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let other = try SyncHarness(server: mac.server)
        defer { other.tearDown() }
        mac.defaults.set(true, forKey: "sync.automatic")
        func save(_ title: String, id: String = "sunday", in h: SyncHarness, at seconds: TimeInterval) throws {
            let url = try LampPresentationDeckStore(rootURL: h.root).save(LampPresentationDeck(
                id: id, title: title, slides: [.init(id: "slide", layout: .title, blocks: [.init(kind: .title, text: title)])]))
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
        }
        /// Both change it, this Mac's version being the later save.
        func bothChange(_ id: String) async throws {
            try save("Theirs", id: id, in: other, at: 2_000)
            try #require(await other.controller.sync(library: other.library))
            try save("Grace \(id)", id: id, in: mac, at: 3_000_000_000)
            try #require(await mac.controller.sync(library: mac.library))
        }
        for id in ["sunday", "monday"] { try save("Agreed", id: id, in: mac, at: 1_000) }
        for h in [mac, other] { try #require(await h.controller.sync(library: h.library)) }
        #expect(mac.controller.keptPresentations == [])

        try await bothChange("sunday")
        let first = mac.controller.keptPresentations
        #expect(first.map(\.name) == ["Grace sunday"] && first.map(\.keptAs) == ["sunday.lampdeck.kept"])
        #expect(first.map(\.reason) == [.savedLaterHere])
        #expect(mac.controller.statusMessage?.contains("kept") == false)
        // The kept file is nothing to send, so no pass follows for it.
        let passes = mac.server.passes
        #expect(await !mac.controller.syncLocalWorkIfAppeared(library: mac.library))
        #expect(mac.server.passes == passes)
        try #require(await mac.controller.sync(library: mac.library))
        #expect(mac.controller.keptPresentations == first)

        // Another joins it, and a relaunch shows both.
        try await bothChange("monday")
        let both = mac.controller.keptPresentations
        #expect(both.map(\.name) == ["Grace sunday", "Grace monday"])
        let reopened = LibrarySyncController(defaults: mac.defaults, passwords: mac.passwords.seam)
        #expect(reopened.keptPresentations == [])
        reopened.readKeptPresentations(library: mac.library)
        #expect(reopened.keptPresentations == both)
        // Only what was on screen is dismissed.
        reopened.dismissKeptPresentations(first, library: mac.library)
        #expect(reopened.keptPresentations == Array(both.dropFirst()))
        reopened.dismissKeptPresentations(both, library: mac.library)
        #expect(reopened.keptPresentations == [])
        try #require(await mac.controller.sync(library: mac.library))
        reopened.readKeptPresentations(library: mac.library)
        #expect(reopened.keptPresentations == [])
    }

    /// A pass that stops part way settles the same one again. Dismissed, it
    /// isn't said again while its file is there. Another version kept under
    /// the same name is.
    @Test func theSameKeptPresentationIsNotSaidTwice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = LampPresentationDeckStore(rootURL: root).decksDirectoryURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.lampdeck.kept")
        try Data("{}".utf8).write(to: file)
        func kept(_ digest: String, name: String = "A") -> LampSyncLibraryPass.KeptDeck {
            .init(path: "Workspaces/Presentations/a.lampdeck", name: name, keptAs: "a.lampdeck.kept", digest: digest, reason: .damaged)
        }
        var held = LampKeptPresentations(stored: nil)
        held.add([kept("1")], inLibraryAt: root)
        held.add([kept("1", name: "Renamed")], inLibraryAt: root)
        #expect(held.waiting(inLibraryAt: root) == [kept("1")])
        #expect(held.waiting(inLibraryAt: root.appendingPathComponent("Other")) == [])
        held.dismiss([kept("1")], inLibraryAt: root)
        held = LampKeptPresentations(stored: held.stored)
        held.add([kept("1")], inLibraryAt: root)
        #expect(held.waiting(inLibraryAt: root) == [])
        held.add([kept("2")], inLibraryAt: root)
        #expect(held.waiting(inLibraryAt: root) == [kept("2")])
        // Moved away since, a version kept anew is news.
        held.dismiss([kept("2")], inLibraryAt: root)
        try FileManager.default.removeItem(at: file)
        held.add([kept("1")], inLibraryAt: root)
        #expect(held.waiting(inLibraryAt: root) == [kept("1")])
        #expect(LampKeptPresentations(stored: Data("x".utf8)).waiting(inLibraryAt: root) == [])
    }

    /// Each says what Lamp did, and nothing of what the library holds now: it
    /// stays up until it's dismissed.
    @Test func keptPresentationsAreOneNotice() {
        func kept(
            _ id: String, _ reason: LampSyncLibraryPass.KeptDeck.Reason, name: String? = nil, _ ending: String = "kept"
        ) -> LampSyncLibraryPass.KeptDeck {
            .init(path: "Workspaces/Presentations/\(id).lampdeck", name: name ?? id, keptAs: "\(id).lampdeck.\(ending)", digest: id, reason: reason)
        }
        let message = LampKeptPresentations.message
        #expect(message([kept("Grace", .savedLaterHere)]) == "The presentation “Grace” was changed on this Mac and on another "
            + "device. This Mac’s version was saved later, so Lamp kept it in your library and put the other in a file beside it.")
        #expect(message([kept("Grace", .sentLaterThere)]) == "The presentation “Grace” was changed on this Mac and on another device. "
            + "The other device’s version was sent later, so Lamp put it in your library and kept this Mac’s in a file beside it.")
        #expect(message([kept("Grace", .undated)]) == "The presentation “Grace” was different on the server, and Lamp couldn’t tell "
            + "which version was saved last. It put the server’s in your library and kept this Mac’s in a file beside it.")
        #expect(message([kept("Grace", .damaged)]) == "The presentation “Grace” had a damaged file on this Mac, so Lamp brought "
            + "back the server’s copy and kept the damaged file beside it.")

        let changed = [kept("A", .savedLaterHere), kept("B", .sentLaterThere)]
        #expect(message(changed) == "The presentations “A” and “B” were changed on this Mac and on another device. Lamp kept "
            + "the later version of each in your library and put the others in files beside them.")
        #expect(message([kept("A", .undated), kept("B", .undated)]) == "The presentations “A” and “B” were different on the server, "
            + "and Lamp couldn’t tell which versions were saved last. It put the server’s in your library and kept this Mac’s in "
            + "files beside them.")
        #expect(message([kept("A", .damaged), kept("B", .damaged)]) == "The presentations “A” and “B” had damaged files on this Mac, "
            + "so Lamp brought back the server’s copies and kept the damaged files beside them.")

        let mixed = message(changed + [kept("C", .damaged)])
        #expect(mixed == message(changed) + " " + message([kept("C", .damaged)]))
        #expect(!mixed.contains("lampdeck"))
        let five = ["A", "B", "C", "D", "E"].map { kept($0, .undated) }
        #expect(message(five).contains("“C”") && message(five).contains(" 2 more were different") && !message(five).contains("“D”"))
        #expect(LampKeptPresentations.files(changed)
            == "Kept in the Presentations folder of your library: A.lampdeck.kept and B.lampdeck.kept")
        for deck in five { #expect(LampKeptPresentations.files(five).contains(deck.keptAs)) }
    }

    /// Kept twice, a deck is one deck, by the name it had last. Two decks
    /// that share a name are two.
    @Test func aPresentationKeptTwiceIsNamedOnce() {
        func kept(
            _ id: String, _ name: String, _ reason: LampSyncLibraryPass.KeptDeck.Reason, _ ending: String
        ) -> LampSyncLibraryPass.KeptDeck {
            .init(path: "Workspaces/Presentations/\(id).lampdeck", name: name, keptAs: "\(id).lampdeck.\(ending)", digest: ending, reason: reason)
        }
        let message = LampKeptPresentations.message
        let twice = [kept("a", "Grace", .savedLaterHere, "kept"), kept("a", "Grace and Truth", .sentLaterThere, "kept-2")]
        #expect(message(twice) == "The presentation “Grace and Truth” was changed on this Mac and on another device more than once. "
            + "Each time, Lamp kept the later version in your library and put the other in a file beside it.")
        #expect(LampKeptPresentations.files(twice)
            == "Kept in the Presentations folder of your library: a.lampdeck.kept and a.lampdeck.kept-2")
        #expect(message([kept("a", "Grace", .undated, "kept"), kept("a", "Grace", .undated, "kept-2")])
            == "The presentation “Grace” was different on the server more than once, and Lamp couldn’t tell which version was saved "
            + "last. Each time, it put the server’s in your library and kept this Mac’s in a file beside it.")
        #expect(message([kept("a", "Grace", .damaged, "damaged"), kept("a", "Grace", .damaged, "damaged-2")])
            == "The presentation “Grace” had a damaged file on this Mac more than once. Each time, Lamp brought back the server’s "
            + "copy and kept the damaged file beside it.")
        #expect(message(twice + [kept("b", "Hope", .savedLaterHere, "kept")])
            .hasPrefix("The presentations “Grace and Truth” and “Hope” were changed"))
        #expect(message([kept("a", "Grace", .damaged, "damaged"), kept("b", "Grace", .damaged, "damaged")])
            .hasPrefix("The presentations “Grace” and “Grace” had"))
        // One name for it in every sentence.
        #expect(!message([kept("a", "Grace", .damaged, "damaged"), kept("a", "Truth", .undated, "kept")]).contains("Grace"))
    }

    /// A library window shows, as it opens, what nobody has been told of yet,
    /// without a pass. A window that never does runs into the time limit.
    @Test(.timeLimit(.minutes(2))) func aLibraryWindowReadsTheKeptPresentationsAsItOpens() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let deck = LampSyncLibraryPass.KeptDeck(
            path: "Workspaces/Presentations/a.lampdeck", name: "Grace", keptAs: "a.lampdeck.kept", digest: "1", reason: .undated)
        var held = LampKeptPresentations(stored: nil)
        held.add([deck], inLibraryAt: h.library.rootURL)
        h.defaults.set(held.stored, forKey: LibrarySyncController.keptPresentationsKey)
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Color.clear.modifier(LibrarySyncSchedule())
            .environmentObject(model).environmentObject(h.controller))
        #expect(h.controller.keptPresentations == [])
        window.showOffScreen()
        window.contentView?.layoutSubtreeIfNeeded()
        for await shown in h.controller.$keptPresentations.values where !shown.isEmpty {
            #expect(shown == [deck])
            break
        }
        try #require(!Task.isCancelled, "the window never read them")
        #expect(h.server.passes == 0)
        // What the launch does next is over before its library goes.
        _ = await h.controller.makeInstalledModulesEditable(library: h.library)
    }

    @Test func deviceNameLookupRunsOffTheMainThread() async {
        let name = await LibrarySyncController.deviceNameForPass {
            Thread.isMainThread ? "main thread" : "Studio"
        }
        #expect(name == "Studio")
        let fallback = await LibrarySyncController.deviceNameForPass { nil }
        #expect(fallback == "Mac")
    }

    // MARK: The harness itself

    /// A fold downloads nothing, so only its own count tells the reader to
    /// read again.
    @Test func aLocalHighlightFoldRefreshesTheReaderWithoutADownload() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let library = h.library
        let primary = try await library.ensureDefaultHighlightSet(translationID: "KJVs")
        let phone = try await library.saveHighlightSet(
            LampHighlightSet(name: "My KJV Highlights", translationID: "KJVs")
        )
        try await library.recordHighlightSetModuleID("kjv-highlights", forSet: phone.id)
        for (offset, setID) in [primary.id, phone.id].enumerated() {
            try await library.saveVerseHighlight(
                translationID: "KJVs", reference: 43_001_001, startOffset: offset * 5,
                endOffset: offset * 5 + 4, setID: setID
            )
        }
        let before = h.controller.libraryChanges
        #expect(await h.controller.sync(library: library))
        #expect(h.controller.tookInLastPass.isEmpty)
        let sets = try await library.highlightSets()
        #expect(sets.map(\.id) == [primary.id])
        let marks = try await library.verseHighlights(setIDs: [primary.id])
        #expect(marks.map(\.startOffset).sorted() == [0, 5])
        #expect(h.controller.libraryChanges > before)
        let parts = h.controller.statusMessage?.components(separatedBy: " — ") ?? []
        #expect(parts.contains("merged 1 duplicate highlight set"))
    }

    /// The default can be the one that goes, where the server already names the other.
    @Test func aSetTheDefaultWasFoldedIntoIsNotDeleted() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let legacy = "personal-highlights:KJV"
        try await h.library.saveHighlightSet(.init(id: legacy, name: "My Highlights", translationID: "KJVs"))
        let primary = try await h.library.ensureDefaultHighlightSet(translationID: "KJV")
        try #require(primary.id == "personal-highlights:KJVs")
        for (offset, id) in [legacy, primary.id].enumerated() {
            try await h.library.saveVerseHighlight(
                translationID: "KJVs", reference: 43_001_001, startOffset: offset * 5, endOffset: offset * 5 + 4, setID: id)
        }
        _ = try #require(try await h.library.foldHighlightSet(primary.id, into: legacy))

        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        await #expect(throws: LampLibraryError.self) { try await model.deleteHighlightSet(id: legacy) }
        #expect(try await h.library.highlightSets().map(\.id) == [legacy])
        #expect(try await h.library.verseHighlights().map(\.startOffset).sorted() == [0, 5])
    }

    /// One no default was folded into is the reader's to delete.
    @Test func aSetOnlyNamedAsADefaultCanBeDeleted() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let legacy = "personal-highlights:KJV"
        try await h.library.saveHighlightSet(.init(id: legacy, name: "Old", translationID: "KJVs"))
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        try await model.deleteHighlightSet(id: legacy)
        #expect(try await h.library.highlightSets().map(\.id) == ["personal-highlights:KJVs"])
    }

    private func duplicatedMark(_ library: LampLibrary) async throws -> LampVerseHighlight {
        try await library.saveHighlightSet(.init(id: "phone", name: "My KJV Highlights", translationID: "KJVs"))
        try await library.recordHighlightSetModuleID("kjv-highlights", forSet: "phone")
        try await library.saveVerseHighlight(
            translationID: "KJVs", reference: 43_001_001, startOffset: 0, endOffset: 4, color: "123456"
        )
        return try await library.saveVerseHighlight(
            translationID: "KJVs", reference: 43_001_001, startOffset: 0, endOffset: 4, color: "123456", setID: "phone"
        )
    }

    @Test func theReaderEditsAMarkWhoseRowTheFoldDropped() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        model.adoptActiveReader(translationID: "KJV", book: 43, chapter: 1, verse: 1, books: [], contents: .empty)
        let translation = try ModuleMediaFixture.translation(id: "KJV", in: h.root)
        _ = try await h.library.install(from: translation)
        let old = try await duplicatedMark(h.library)
        for id in ["personal-highlights:KJVs", "phone"] {
            try await h.library.saveVerseHighlight(
                translationID: "KJV", reference: old.reference, startOffset: 7, endOffset: 10, setID: id
            )
        }
        let results = try await h.library.searchModules(
            query: "", kinds: [.highlights], moduleIDs: ["phone"], listsHighlights: true
        )
        let found = try #require(results.compactMap(\.personalHighlight).first { $0.startOffset == 7 })
        #expect(await h.controller.sync(library: h.library))
        let joined = try #require(try await h.library.verseHighlights().first)
        #expect(joined.id != old.id)
        try await model.deleteVerseHighlight(found)
        #expect(try await h.library.verseHighlights().map(\.startOffset) == [0])
        try await model.restyleVerseHighlight(old, color: "ABCDEF", style: .highlight)
        let marks = try await h.library.verseHighlights()
        #expect(marks.map(\.color) == ["ABCDEF"])
        #expect(marks.map(\.setID) == ["personal-highlights:KJVs"])
        #expect(model.personalHighlights(for: old.reference) == marks)
    }

    @Test func aFoldRefreshesTheReaderEvenWhenTheBundleWriteFails() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        // Claim the server first so the failing write follows the gather.
        #expect(await h.controller.sync(library: h.library))
        _ = try await duplicatedMark(h.library)
        let before = h.controller.libraryChanges
        struct Down: Error {}
        let writes = Counter()
        h.server.onRequest { request in
            if request.method == .put, request.path == LampSyncFolderLayout.bundlePath,
               writes.next() == 1 { throw Down() }
        }
        #expect(await !h.controller.sync(library: h.library))
        #expect(try await h.library.highlightSets().map(\.id) == ["personal-highlights:KJVs"])
        #expect(h.controller.libraryChanges > before)
        #expect(await h.controller.sync(library: h.library))
        #expect(try await h.library.verseHighlights().map(\.color) == ["123456"])
    }

    @Test func aFoldInAFailedRemoteCheckStillRefreshesTheReader() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        h.controller.remoteCheckQuiet = 0
        #expect(await h.controller.sync(library: h.library))
        #expect(await !h.controller.syncRemoteChangesIfAny(library: h.library), "the first look takes the mark")
        _ = try await duplicatedMark(h.library)
        let path = LampSyncFolderLayout.bundlePath
        h.server.put(try #require(h.server.data(at: path)), at: path)
        struct Down: Error {}
        h.server.onRequest { request in
            if request.method == .put, request.path == path { throw Down() }
        }
        #expect(await h.controller.syncRemoteChangesIfAny(library: h.library))
        #expect(h.controller.errorMessage != nil)
        #expect(try await h.library.highlightSets().map(\.id) == ["personal-highlights:KJVs"])
    }

    @Test func aMarkRemovedInAnotherTranslationsSearchLeavesEveryPage() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let reference = 43_001_001
        _ = try await h.library.install(from: ModuleMediaFixture.translation(id: "KJV", in: h.root))
        model.adoptActiveReader(translationID: "KJV", book: 43, chapter: 1, verse: 1, books: [], contents: .empty)
        for offset in [0, 6] {
            try await model.saveVerseHighlight(
                reference: reference, startOffset: offset, endOffset: offset + 4,
                style: .highlight, color: "123456", setID: "personal-highlights:KJVs", translationID: "KJV"
            )
        }
        let marks = model.personalHighlights(for: reference, in: "KJV")
        #expect(marks.map(\.startOffset) == [0, 6])
        // The front window turns to another translation without reading it.
        model.adoptActiveReader(translationID: "ESV", book: 43, chapter: 1, verse: 1, books: [], contents: .empty)
        try await model.deleteVerseHighlight(marks[0])
        #expect(model.personalHighlights(for: reference, in: "KJV").map(\.startOffset) == [6])
        #expect(model.personalHighlights(for: reference, in: "ESV").isEmpty)
    }

    @Test func failedConflictRefreshKeepsTheListAndThePassError() async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let writing = LampDevotional(
            id: "shared", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
            title: "Shared", content: "Here", created: date, lastModified: date
        )
        try await mac.library.savePersonalDevotional(writing, preserveLastModified: true)
        let file = mac.root.appendingPathComponent("shown.lamp")
        try LampPersonalWritingFile.archive([writing.withContent("There")]).write(to: file)
        _ = try await mac.library.setAsideSyncConflicts(from: file)
        await mac.controller.refreshConflicts(library: mac.library)
        let shown = try #require(mac.controller.conflicts.first)

        // A directory in place of the database makes every refresh fail.
        let broken = LampLibrary(rootURL: mac.root.appendingPathComponent("broken"))
        try FileManager.default.createDirectory(
            at: broken.rootURL.appendingPathComponent("UserData.sqlite"), withIntermediateDirectories: true
        )
        await mac.controller.refreshConflicts(library: broken)
        #expect(mac.controller.errorMessage != nil)
        #expect(mac.controller.conflicts.map(\.copies) == [shown.copies])

        mac.passwords.unreadable = true
        #expect(await mac.controller.sync(library: broken) == false)
        #expect(mac.controller.errorMessage == LampSyncErrorText.sentence(for: KeychainLocked()))
        #expect(mac.controller.conflicts.map(\.copies) == [shown.copies])
    }

    @Test(arguments: [LampSyncConflict.Kind.devotional, .note], [false, true])
    func aClickAfterAPassReplacesTheOtherCopyReloadsWithoutWriting(
        kind: LampSyncConflict.Kind, dismiss: Bool
    ) async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let peer = try SyncHarness(server: mac.server)
        defer { peer.tearDown() }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func save(_ library: LampLibrary, _ text: String) async throws {
            switch kind {
            case .devotional:
                try await library.savePersonalDevotional(LampDevotional(
                    id: "shared", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                    title: "Shared", content: text, created: date, lastModified: date
                ), preserveLastModified: true)
            case .note:
                try await library.saveVerseNote(LampVerseNote(
                    id: "personal-notes:43003016", reference: 43_003_016, content: text, lastModified: date
                ), preserveLastModified: true)
            }
        }
        try await save(mac.library, "Here")
        try await save(peer.library, "Shown")
        let file = mac.root.appendingPathComponent("shown.lamp")
        try await peer.library.exportPersonalModule(kind == .note ? .notes : .writing, format: .lamp, to: file)
        _ = try await mac.library.setAsideSyncConflicts(from: file)
        await mac.controller.refreshConflicts(library: mac.library)
        let shown = try #require(mac.controller.conflicts.first)
        try #require(shown.preview.otherDevicePreview == "Shown")
        try await save(peer.library, "Replacement")
        _ = await peer.controller.sync(library: peer.library)
        // Run the pass through another controller so only the click can
        // refresh the list that still shows the first incoming copy.
        let server = mac.server
        let pass = LibrarySyncController(
            defaults: mac.defaults, passwords: mac.passwords.seam,
            makeWebDAVStore: { server.store(at: $0, credentials: $1) }
        )
        _ = await pass.sync(library: mac.library)
        try #require(mac.controller.conflicts.first?.copies == shown.copies)
        let latest = try #require(try await mac.library.pendingSyncConflictPairs().first)
        try #require(latest.conflict.otherDevicePreview == "Replacement")
        let ledger = try await mac.library.personalDeletionLedger()
        if dismiss {
            await mac.controller.dismiss(shown, library: mac.library)
        } else {
            await mac.controller.resolve(shown, keeping: .otherDevice, library: mac.library)
        }
        #expect(mac.controller.errorMessage == "The copies changed, so your choice wasn’t applied.")
        #expect(mac.controller.conflicts.first?.copies == latest.copies)
        #expect(try await mac.library.syncConflictCopies(id: shown.preview.id) == latest.copies)
        #expect(try await mac.library.personalDeletionLedger() == ledger)
        let refreshed = try #require(mac.controller.conflicts.first)
        if dismiss {
            await mac.controller.dismiss(refreshed, library: mac.library)
        } else {
            await mac.controller.resolve(refreshed, keeping: .otherDevice, library: mac.library)
        }
        #expect(mac.controller.conflicts.isEmpty)
        #expect(mac.controller.errorMessage == nil)
        let expected = dismiss ? "Here" : "Replacement"
        switch kind {
        case .devotional:
            #expect(try await mac.library.heldWriting(id: "shared")?.content == expected)
        case .note:
            #expect(try await mac.library.verseNotes(reference: 43_003_016).first?.content == expected)
        }
    }

    /// A whole pass runs against the fake, and the next finds nothing to
    /// write: what every other test here stands on.
    @Test func anEmptyLibrarySyncsAndASecondPassWritesNothing() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        #expect(!harness.server.paths.isEmpty, "the bundle went up")
        let connection = try #require(harness.server.connections.first)
        #expect(connection.url.absoluteString == SyncHarness.endpoint)
        #expect(connection.username == SyncHarness.username && connection.password == SyncHarness.password)

        let written = harness.server.writes.count
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == written, "\(harness.server.writes.dropFirst(written))")
    }

    @Test(arguments: [false, true])
    func aMarkedSkillReferenceIsRemovedOnBothMacs(legacyQueue: Bool) async throws {
        let first = try SyncHarness()
        defer { first.tearDown() }
        let second = try SyncHarness(server: first.server)
        defer { second.tearDown() }
        let skill = "series-planner"
        let reference = "references/\u{301}notes.md"
        let path = "Workspaces/Skills/\(skill)/" + reference
        let header = "Workspaces/Skills/\(skill)/SKILL.md"
        try await LampWorkspaceSkillStore.saveSkill(
            name: skill, description: "Plans a series", instructions: "Plan.", in: first.root, defaults: first.defaults
        )
        try await LampWorkspaceSkillStore.saveReference(
            ofSkill: skill, relativePath: reference, text: "Notes", in: first.root, creating: true, defaults: first.defaults
        )
        let files = try await LampWorkspaceSkillStore.markdownFiles(ofSkill: skill, in: first.root)
        #expect(files.map(\.path) == ["SKILL.md", reference])
        let marks = LampSyncLocalWork.workspaceMarks(inLibraryAt: first.root, includingWorkspaceFiles: true)
        #expect(marks["AgentSkills/\(skill)/" + reference] != nil)
        try #require(await first.controller.sync(library: first.library))
        let bundle = try #require(first.server.data(at: LampSyncFolderLayout.bundlePath))
        let manifest = try LampSyncSettingsBundle.decode(bundle).manifest
        let entry = try #require(manifest.entry(at: path))
        #expect(entry.isMember)
        try #require(await second.controller.sync(library: second.library))
        let received = LampWorkspaceSkillStore.catalogDirectory(in: second.root).appendingPathComponent(skill)
        #expect(try Data(contentsOf: received.appendingPathComponent(reference)) == Data("Notes".utf8))

        let stamp = try #require(entry.presentSince) + 10_000
        if legacyQueue {
            try FileManager.default.removeItem(at: LampWorkspaceSkillStore.catalogDirectory(in: first.root)
                .appendingPathComponent(skill))
            let old = #"{"removedAt":{"\#(header)":\#(stamp),"\#(path)":\#(stamp)}}"#
            try Data(old.utf8).write(to: LampSyncRemovedModules.url(inLibraryAt: first.root))
        } else {
            try await LampWorkspaceSkillStore.deleteSkill(
                named: skill, in: first.root, now: Date(timeIntervalSince1970: Double(stamp) / 1000),
                defaults: first.defaults
            )
        }
        let queued = LampSyncRemovedModules.load(fromLibraryAt: first.root).removedAt
        #expect(Set(queued.keys) == [header, path])
        let plan = LampSyncFilePlan.plan(manifest: manifest, local: [], deletedLocally: queued, listing: [:])
        #expect(plan.tombstone == queued)
        #expect(plan.reap[path] == entry.revision)
        try #require(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: path) == nil)
        try #require(await second.controller.sync(library: second.library))
        #expect(!FileManager.default.fileExists(atPath: received.appendingPathComponent(reference).path))
        #expect(!FileManager.default.fileExists(atPath: received.path))
    }

    /// With workspace sync off, a pass publishes a writing's documents and
    /// nothing else of its workspace (`decisions/0024`): the setting reaches
    /// core's pass when the controller starts it.
    @Test func withWorkspaceSyncOffAPassSendsTheDocumentsAlone() async throws {
        let harness = try SyncHarness(workspaceSync: false)
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        try Data("# Outline".utf8).write(to: harness.workspace.appendingPathComponent("outline.md"))

        #expect(await harness.controller.sync(library: harness.library))

        #expect(harness.server.paths.contains { $0.hasSuffix("/Documents/outline.md") }, "\(harness.server.paths)")
        #expect(harness.serverPath(of: "history.pdf") == nil, "\(harness.server.paths)")
    }

    @Test func aLaterLocalPickIsReportedOnlyAsSent() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let path = "Commentaries/R.lamp"
        let remote = try CommentaryFixture.lamp(
            id: "R", pictures: ["one.png"], in: harness.root.appendingPathComponent("remote")
        )
        harness.server.put(try Data(contentsOf: remote), at: path)
        let manifest = try LampSyncLibraryManifest().recordingWrite(
            path, revision: harness.server.revision(at: path), replacing: nil, at: 10_000
        )
        harness.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        try LampSyncFileRecords().save(toLibraryAt: harness.root)
        let local = try CommentaryFixture.lamp(
            id: "R", pictures: [], in: harness.root.appendingPathComponent("local")
        )
        _ = try await LampLibrary.$fixedMilliseconds.withValue(11_000) {
            try await harness.library.install(from: local)
        }

        harness.defaults.set(true, forKey: "sync.automatic")
        LampSyncRequest.wantAPass()
        let changed = await harness.controller.syncLocalWorkIfAppeared(library: harness.library)

        let status = try #require(harness.controller.statusMessage)
        let sent = try #require(status.components(separatedBy: " — ").first { $0.hasPrefix("sent ") })
        #expect(sent.contains("R.lamp"))
        #expect(!status.contains("brought down"))
        #expect(harness.controller.tookInLastPass.isEmpty)
        #expect(!changed)
    }

    /// Another Mac's clock is a minute fast. One quiet pass follows its note,
    /// and an edit made here before that minute is up still goes.
    @Test func anEditGoesWhileAnArrivalIsDatedAhead() async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let other = try SyncHarness(server: mac.server)
        defer { other.tearDown() }
        mac.defaults.set(true, forKey: "sync.automatic")
        func write(_ words: String, on verse: Int, in h: SyncHarness, at time: Int64) async throws {
            _ = try await LampLibrary.$fixedMilliseconds.withValue(time) {
                try await h.library.setPersonalVerseNote(reference: verse, content: words)
            }
        }
        try #require(await mac.controller.sync(library: mac.library))
        try await write("Ahead", on: 1_001_001, in: other, at: 1_800_000_060_000)
        try #require(await other.controller.sync(library: other.library))
        try #require(await mac.controller.sync(library: mac.library))
        try #require(try await mac.library.verseNotes(reference: 1_001_001).map(\.content) == ["Ahead"])

        let arrived = mac.server.passes
        await mac.controller.syncLocalWorkIfAppeared(library: mac.library)
        #expect(mac.server.passes == arrived + 1)
        await mac.controller.syncLocalWorkIfAppeared(library: mac.library)
        #expect(mac.server.passes == arrived + 1, "nothing is left to say")
        let passes = mac.server.passes
        try await write("Mine", on: 1_001_002, in: mac, at: 1_800_000_000_000)
        await mac.controller.syncLocalWorkIfAppeared(library: mac.library)
        #expect(mac.server.passes == passes + 1)
        try #require(await other.controller.sync(library: other.library))
        #expect(try await other.library.verseNotes(reference: 1_001_002).map(\.content) == ["Mine"])
    }

    /// The pass that publishes this Mac's own work can be the one that takes in
    /// a deletion made elsewhere, and no path it brought down says so.
    @Test func aDeletionElsewhereRefreshesTheScreensAfterAPassForThisMacsWork() async throws {
        try await withAWritingDeletedOnAnotherMac { mac in
            mac.defaults.set(true, forKey: "sync.automatic")

            let changed = await mac.controller.syncLocalWorkIfAppeared(library: mac.library)
            let writings = try await mac.library.personalDevotionals()
            #expect(writings.isEmpty)
            #expect(mac.controller.tookInLastPass.isEmpty)
            #expect(changed)

            // Said once: the passes after it have nothing to show.
            let changes = mac.controller.libraryChanges
            #expect(await mac.controller.sync(library: mac.library))
            #expect(mac.controller.libraryChanges == changes)
        }
    }

    /// A pass that threw has no result, so the next one to finish says it.
    @Test func aDeletionTakenInByAFailedPassRefreshesTheScreensOnce() async throws {
        try await withAWritingDeletedOnAnotherMac { mac in
            struct Down: Error {}
            let writes = Counter()
            mac.server.onRequest { request in
                if request.method == .put, request.path == LampSyncFolderLayout.bundlePath,
                   writes.next() == 1 { throw Down() }
            }
            let changes = mac.controller.libraryChanges
            #expect(await !mac.controller.sync(library: mac.library))
            let writings = try await mac.library.personalDevotionals()
            #expect(writings.isEmpty)

            #expect(await mac.controller.sync(library: mac.library))
            #expect(mac.controller.tookInLastPass.isEmpty)
            #expect(mac.controller.libraryChanges == changes + 1)
            #expect(await mac.controller.sync(library: mac.library))
            #expect(mac.controller.libraryChanges == changes + 1)
        }
    }

    /// An open note is read again when it is told of a change. No refresh
    /// follows a pass that a setting started, or one that failed once the
    /// note was in, and Save would put the older words over the newer.
    @Test(arguments: [false, true])
    func aPassThatBringsANoteTellsWhatShowsIt(failsAfterwards: Bool) async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let other = try SyncHarness(server: mac.server)
        defer { other.tearDown() }
        let verse = 1_001_001
        _ = try await LampLibrary.$fixedMilliseconds.withValue(1_800_000_000_000) {
            try await other.library.setPersonalVerseNote(reference: verse, content: "Before")
        }
        try #require(await other.controller.sync(library: other.library))
        try #require(await mac.controller.sync(library: mac.library))
        let model = LibraryModel(library: mac.library, defaults: mac.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        var told = 0
        let hearing = model.notesAndHighlightsChanged.sink { told += 1 }
        defer { hearing.cancel() }

        _ = try await LampLibrary.$fixedMilliseconds.withValue(1_800_000_010_000) {
            try await other.library.setPersonalVerseNote(reference: verse, content: "After")
            // Has the pass write the bundle, which fails.
            try await mac.library.setPersonalVerseNote(reference: verse + 1, content: "Mine")
        }
        await model.refreshNow()
        told = 0
        try #require(await other.controller.sync(library: other.library))
        struct Down: Error {}
        if failsAfterwards {
            mac.server.onRequest { request in
                if request.method == .put, request.path == LampSyncFolderLayout.bundlePath { throw Down() }
            }
        }
        #expect(await mac.controller.syncAsked(library: mac.library) != failsAfterwards)
        try #require(try await mac.library.verseNotes(reference: verse).map(\.content) == ["After"])
        for _ in 0..<500 where told == 0 {
            _ = try await mac.library.personalRevision(of: .note)
            await Task.yield()
        }
        #expect(told == 1)
    }

    /// A Mac that shared a writing with another, which has since deleted it.
    /// It is still here, beside a note that hasn't been sent.
    private func withAWritingDeletedOnAnotherMac(_ body: (SyncHarness) async throws -> Void) async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let other = try SyncHarness(server: mac.server)
        defer { other.tearDown() }
        try await LampLibrary.$fixedMilliseconds.withValue(1_800_000_000_000) {
            try await saveWriting("lent", "Lent", "Forty days.", in: other)
        }
        try #require(await other.controller.sync(library: other.library))
        try #require(await mac.controller.sync(library: mac.library))
        try #require(try await mac.library.personalDevotionals().map(\.id) == ["lent"])
        try await LampLibrary.$fixedMilliseconds.withValue(1_800_000_010_000) {
            _ = try await other.library.deletePersonalDevotional(id: "lent")
            _ = try await mac.library.setPersonalVerseNote(reference: 1_001_001, content: "Light")
        }
        try #require(await other.controller.sync(library: other.library))
        try await body(mac)
    }

    private func saveWriting(_ id: String, _ title: String, _ content: String, in harness: SyncHarness) async throws {
        try await harness.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing", title: title, content: content
        ))
    }

    @Test func writingsWaitingForAPictureHaveLinesOfTheirOwn() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let link = "![Sun](lamp-media://other/sun.png)"
        try await saveWriting("lent", "Lent", link, in: harness)
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.waitingWritings == [
            "“Lent” is waiting to sync. It links to another writing’s picture, “sun.png”. "
                + "Take the link out, and add the picture to this writing if you want it here. "
                + "The writing is only on this device."
        ])
        let status = try #require(harness.controller.statusMessage)
        #expect(status.contains(" — sent ") && status.contains("writing.lamp"))
        #expect(!status.contains("Lent") && !status.contains("waiting") && !status.contains("not sent"))

        for title in ["Advent", "Easter", "Epiphany", "Pentecost"] {
            try await saveWriting(title.lowercased(), title, link, in: harness)
        }
        #expect(await harness.controller.sync(library: harness.library))
        let lines = harness.controller.waitingWritings
        #expect(lines.count == 4)
        #expect(lines.prefix(3).allSatisfy { $0.contains("is waiting to sync.") })
        #expect(lines.last == "2 more writings are waiting.")
        #expect(NSHostingView(rootView: WaitingWritingsRow(lines: lines)).fittingSize.height > 0)
        #expect(NSHostingView(rootView: WaitingWritingsRow(lines: [])).fittingSize.height == 0)
    }

    /// An undone import's deck was never the server's, so the one another Mac
    /// has there under its ID stays. Once this Mac has had that one from the
    /// server, deleting it takes it from both.
    @Test func aDeckAnImportMadeIsDeletedOnlyWhereItHadGone() async throws {
        let mac = try SyncHarness()
        defer { mac.tearDown() }
        let other = try SyncHarness(server: mac.server)
        defer { other.tearDown() }
        func deck(in h: SyncHarness) throws -> LampPresentationDeck? { try LampPresentationDeckStore(rootURL: h.root).deck(id: "sunday") }
        func save(_ title: String, in h: SyncHarness) throws -> LampPresentationDeck {
            let deck = LampPresentationDeck(
                id: "sunday", title: title, slides: [.init(id: "slide", layout: .title, blocks: [.init(kind: .title, text: title)])])
            let url = try LampPresentationDeckStore(rootURL: h.root).save(deck)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
            return deck
        }
        func deleteHere(_ deck: LampPresentationDeck) async throws {
            #expect(try await LampMacWritingImportStore(library: mac.library).deleteImportedDeck(id: deck.id, expecting: deck))
        }
        _ = try save("Theirs", in: other)
        try #require(await other.controller.sync(library: other.library))
        try await deleteHere(try save("Imported", in: mac))
        for h in [mac, other, mac] { try #require(await h.controller.sync(library: h.library)) }
        let here = try #require(try deck(in: mac))
        #expect(try here.title == "Theirs" && deck(in: other)?.title == "Theirs")

        try await deleteHere(here)
        for h in [mac, other, mac] { try #require(await h.controller.sync(library: h.library)) }
        #expect(try deck(in: mac) == nil && deck(in: other) == nil)
        #expect(mac.server.data(at: "Workspaces/Presentations/sunday.lampdeck") == nil)
    }

    /// Two failures that stand from pass to pass once kept a new one off the
    /// status line, and it was said nowhere else.
    @Test func aNewFailureIsSaidBeforeThoseThatStand() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        func damaged(_ name: String) { harness.server.put(Data("damaged".utf8), at: "Workspaces/Presentations/\(name).lampdeck") }
        ["advent", "easter"].forEach(damaged)
        _ = await controller.sync(library: harness.library)
        let standing = controller.failures
        try #require(standing.count == 2)
        // One that another follows loses its full stop.
        func open(_ failure: String) -> String { String(failure.dropLast(failure.hasSuffix(".") ? 1 : 0)) }
        #expect(LibrarySyncController.summary(of: ["One.", "Two."]) == "One; Two.")
        #expect(LibrarySyncController.summary(of: ["One.", "Two.", "Three."]) == "One; Two; and 1 more")
        #expect(controller.statusMessage?.hasSuffix("\(open(standing[0])); \(standing[1])") == true)

        damaged("lent")
        _ = await controller.sync(library: harness.library)
        try #require(controller.failures.count == 3)
        #expect(controller.failures[0].contains("lent") && Array(controller.failures[1...]) == standing)
        let status = try #require(controller.statusMessage)
        #expect(status.hasSuffix("\(open(controller.failures[0])); \(open(standing[0])); and 1 more"))
        // It stands from now on, and stays in its place.
        let all = controller.failures
        _ = await controller.sync(library: harness.library)
        #expect(controller.failures == all)

        // Settings lists every one where the line has no room for them.
        func height(_ failures: [String]) -> CGFloat {
            NSHostingView(rootView: SyncFailuresRow(failures: failures, isOpen: true).frame(width: 400)).fittingSize.height
        }
        #expect(height(standing) == 0)
        #expect(height(all) > 0 && height(all + all) > height(all))
        controller.provider = .off
        #expect(controller.failures.isEmpty)
    }

    @Test func waitingWritingsStayUntilAFinishedPassFindsNone() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try await saveWriting("lent", "Lent", "![Sun](lamp-media://other/sun.png)", in: harness)
        #expect(await controller.sync(library: harness.library))
        let waiting = controller.waitingWritings
        try #require(waiting.count == 1)

        // Mended here, but no pass has finished to say so.
        try await saveWriting("lent", "Lent", "No picture", in: harness)
        struct Down: Error {}
        harness.server.onRequest { request in
            if request.method == .list, request.path == "Notes" { throw Down() }
        }
        #expect(await controller.sync(library: harness.library) == false)
        #expect(controller.waitingWritings == waiting, "failed")

        var pass: Task<Bool, Never>?
        harness.server.onRequest { _ in await MainActor.run { pass?.cancel() } }
        pass = Task { await controller.sync(library: harness.library) }
        #expect(await pass?.value == false)
        #expect(controller.waitingWritings == waiting, "cancelled")

        var whileSyncing: [String]?
        harness.duringThePass { whileSyncing = controller.waitingWritings }
        #expect(await controller.sync(library: harness.library))
        #expect(whileSyncing == waiting)
        #expect(controller.waitingWritings.isEmpty)
    }

    /// The lines speak of what one server has.
    @Test func waitingWritingsGoWithTheServerTheyWaitFor() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try await saveWriting("lent", "Lent", "![Sun](lamp-media://other/sun.png)", in: harness)
        #expect(await controller.sync(library: harness.library))
        try #require(controller.waitingWritings.count == 1)
        controller.provider = .off
        #expect(controller.waitingWritings.isEmpty)

        // Turned off while a pass runs, which then stops.
        controller.provider = .webDAV
        harness.duringThePass { controller.provider = .off }
        #expect(await !controller.sync(library: harness.library))
        #expect(controller.waitingWritings.isEmpty)

        // Turned off before it begins, as the server's layout is checked.
        controller.provider = .webDAV
        let requests = Counter()
        harness.server.onRequest { _ in
            if requests.next() == 1 { await MainActor.run { controller.provider = .off } }
        }
        #expect(await !controller.sync(library: harness.library))
        #expect(controller.waitingWritings.isEmpty)
    }

    @Test func aMarkedUploadIsReportedByFilename() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let name = "\u{FF9E}history.pdf"
        try await harness.attach(name, "History")
        #expect(await harness.controller.sync(library: harness.library))
        let status = try #require(harness.controller.statusMessage)
        #expect(Data(status.utf8).range(of: Data((" " + name).utf8)) != nil)
    }

    /// A requested source goes back to the server and Download brings the
    /// same bytes home.
    @Test func aSourceGoesAndComesBackTheSameBytes() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let file = try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        #expect(harness.serverPath(of: "history.pdf") != nil, "\(harness.server.paths) file \(file.path)")

        try await harness.request("history.pdf")
        #expect(await harness.controller.sync(library: harness.library))
        #expect(!harness.isHere("history.pdf"), "\(harness.refusal() ?? "no refusal")")
        #expect(harness.controller.destinationIsLocked)
        #expect(harness.server.readBacks.count == 1, "\(harness.server.requests.suffix(12))")

        await harness.controller.downloadEverySourceOnTheServer(library: harness.library)
        #expect(try Data(contentsOf: file) == Data("Daniell, 1870".utf8))
        #expect(!harness.controller.destinationIsLocked)
    }

    // MARK: A commentary's pictures

    /// Two Macs on one library, the first holding commentary `R`, whose
    /// volume names `one.png`, without the picture yet.
    private func twoMacsWithACommentary() async throws -> (first: SyncHarness, second: SyncHarness) {
        let first = try SyncHarness()
        let second = try SyncHarness(server: first.server)
        let module = try CommentaryFixture.lamp(
            id: "R", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures", isDirectory: true)
        )
        try await first.library.install(from: module)
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "Commentaries/R.lamp") != nil, "\(first.server.paths)")
        return (first, second)
    }

    private func picture(_ name: String, of harness: SyncHarness) -> URL {
        harness.root.appendingPathComponent("Media/Commentaries/R/\(name)")
    }

    private func moduleFetches(_ server: FakeWebDAVServer) -> Int {
        server.requests.filter { $0.path == "Commentaries/R.lamp" && ($0.method == .get || $0.method == .streamedGet) }.count
    }

    /// A commentary whose picture the server does not hold yet is installed
    /// all the same, and not fetched and imported again on the next pass;
    /// the picture arrives as a member once the Mac holding it publishes it.
    @Test func aCommentaryArrivesBeforeItsPictureAndThePictureFollows() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }

        #expect(await second.controller.sync(library: second.library))
        #expect(second.controller.errorMessage == nil, "\(second.controller.errorMessage ?? "")")
        #expect(try await second.library.installedModules().contains { $0.kind == .commentary && $0.id == "R" })
        let fetched = moduleFetches(second.server)
        #expect(fetched == 1)
        #expect(await second.controller.sync(library: second.library))
        #expect(moduleFetches(second.server) == fetched, "the commentary was fetched again: its install was not recorded")

        // Put there by hand, on the Mac that has it: the first copy.
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8), "\(first.server.paths)")

        #expect(await second.controller.sync(library: second.library))
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(moduleFetches(second.server) == fetched)
    }

    /// A folder where the picture goes keeps its files: the pass neither
    /// fetches nor installs the picture there, and says where.
    @Test func aFolderWhereAPictureGoesKeepsItsFiles() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") != nil)
        let mine = picture("one.png", of: second).appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)

        _ = await second.controller.sync(library: second.library)

        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
        #expect(
            !second.server.requests.contains { $0.path == "CommentaryMedia/R/one.png" && ($0.method == .get || $0.method == .streamedGet) },
            "fetched over a folder: \(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })"
        )
    }

    private func pictureFetches(_ server: FakeWebDAVServer, _ path: String = "CommentaryMedia/R/one.png") -> Int {
        server.requests.filter { $0.path == path && ($0.method == .get || $0.method == .streamedGet) }.count
    }

    /// The first Mac publishes `one.png`.
    private func publishThePicture(from first: SyncHarness) async throws {
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8))
    }

    /// A link on the way to the picture's folder: the pass fetches nothing
    /// it could not install, and says so.
    @Test(arguments: ["Media/Commentaries/R", "Media/Commentaries"])
    func aLinkOnTheWayToAPictureFetchesNothing(linked: String) async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        let elsewhere = second.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let link = second.root.appendingPathComponent(linked)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let before = pictureFetches(second.server)

        _ = await second.controller.sync(library: second.library)

        #expect(pictureFetches(second.server) == before, "\(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })")
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    /// A picture of another spelling here, `One.png` beside the server's
    /// `one.png`: neither is fetched nor sent, and both stay as they are.
    @Test func aPictureOfAnotherSpellingHereIsLeftAloneBothWays() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        let mine = picture("One.png", of: second)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)
        let before = pictureFetches(second.server)

        _ = await second.controller.sync(library: second.library)

        #expect(pictureFetches(second.server) == before, "\(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })")
        #expect(second.server.data(at: "CommentaryMedia/R/One.png") == nil, "the one here was sent")
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8))
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
    }

    /// A commentary's pictures come as manifest members, as a book's do:
    /// a first sync fetches each exactly once, and none by the names the
    /// commentary's volumes give.
    @Test func aFirstSyncFetchesEachPictureOnce() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("two.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a chart".utf8).write(to: picture("two.png", of: first))
        try await publishThePicture(from: first)
        #expect(first.server.data(at: "CommentaryMedia/R/two.png") == Data("a chart".utf8))

        #expect(await second.controller.sync(library: second.library))

        #expect(pictureFetches(second.server, "CommentaryMedia/R/one.png") == 1)
        #expect(pictureFetches(second.server, "CommentaryMedia/R/two.png") == 1)
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(try Data(contentsOf: picture("two.png", of: second)) == Data("a chart".utf8))
    }

    /// Codex's case: `R` installed here, and in one pass the server's
    /// listing shows `r.lamp`, which no manifest names yet, while the
    /// manifest names `R`'s picture. The pass installs `r` first and the
    /// picture is then not put in the folder both name on this volume.
    @Test func aCommentaryFoundByTheListingCountsForItsFolder() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        #expect(await second.controller.sync(library: second.library), "R arrives")
        try await publishThePicture(from: first)
        let other = try CommentaryFixture.lamp(
            id: "r", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures-r", isDirectory: true)
        )
        first.server.put(try Data(contentsOf: other), at: "Commentaries/r.lamp")

        _ = await second.controller.sync(library: second.library)

        let held = try await second.library.installedModules().filter { $0.kind == .commentary }.map(\.id)
        #expect(held.contains("r") && held.contains("R"), "\(held)")
        #expect(!FileManager.default.fileExists(atPath: picture("one.png", of: second).path))
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
    }

    /// A picture sent by a pass whose bundle write then failed, so that the
    /// server holds it and the manifest does not name it: the publisher's
    /// next pass finds the same bytes there and names it in the bundle as
    /// its write (core 50383ec), and another Mac then receives it. Before
    /// that fix the picture was never named, and this failed.
    @Test
    func aPictureSentWithoutItsBundleIsNamedByTheNextPass() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        struct Down: Error {}
        let bundle = LampSyncFolderLayout.bundlePath
        first.server.onRequest { request in
            if request.method == .put, request.path == bundle { throw Down() }
        }
        _ = await first.controller.sync(library: first.library)
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8), "the picture went up")
        first.server.onRequest(nil)
        #expect(await first.controller.sync(library: first.library), "the pass that settles it")

        #expect(await second.controller.sync(library: second.library))
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
    }

    /// A pass with nothing to move asks the server nothing about a
    /// commentary's pictures: the plan decides one by whether it is held,
    /// never by its revision, and asking a folder provider reads the file.
    @Test func aQuietPassAsksNothingOfThePictures() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        #expect(await second.controller.sync(library: second.library))
        #expect(FileManager.default.fileExists(atPath: picture("one.png", of: second).path))
        let before = second.server.requests.count

        #expect(await second.controller.sync(library: second.library))

        let asked = second.server.requests.dropFirst(before).filter { $0.path.hasPrefix("CommentaryMedia") }
        #expect(asked.isEmpty, "\(asked)")
    }

    /// Codex's case, for a first copy: `R` held with a picture not yet sent,
    /// and the server listing `r.lamp`, which no manifest names. The pass
    /// that installs `r` sends no first copy, and the next gives `R` no
    /// folder, so `R`'s picture, in the folder the two share on this volume,
    /// is never sent; the reason is said.
    @Test func aFirstCopyIsNotSentFromAFolderTheListingMakesShared() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        let other = try CommentaryFixture.lamp(
            id: "r", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures-r", isDirectory: true)
        )
        first.server.put(try Data(contentsOf: other), at: "Commentaries/r.lamp")
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))

        // The pass that installs `r` holds every first copy back.
        _ = await first.controller.sync(library: first.library)
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == nil, "sent from a shared folder")

        // The next, with `r` installed, gives `R` no folder, and says so.
        _ = await first.controller.sync(library: first.library)
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == nil, "sent from a shared folder")
        #expect(try Data(contentsOf: picture("one.png", of: first)) == Data("a map".utf8))
        #expect(first.controller.statusMessage?.contains("CommentaryMedia/R") == true, "\(first.controller.statusMessage ?? "")")
    }

    /// Codex's case, where the gather's listing of `Commentaries/` fails:
    /// an error, never an empty folder. Every first copy waits, so the pass
    /// that installs `r` does not send `R`'s picture from the folder they
    /// then share; and the next pass, with `r` installed, gives `R` no
    /// folder to send it from.
    @Test func aFirstCopyWaitsWhileTheListingCannotBeRead() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        let other = try CommentaryFixture.lamp(
            id: "r", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures-r", isDirectory: true)
        )
        first.server.put(try Data(contentsOf: other), at: "Commentaries/r.lamp")
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        struct Unreachable: Error {}
        let lists = Counter()
        first.server.onRequest { request in
            if request.method == .list, request.path == "Commentaries", lists.next() == 1 { throw Unreachable() }
        }

        _ = await first.controller.sync(library: first.library)
        #expect(try await first.library.installedModules().contains { $0.kind == .commentary && $0.id == "r" })
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == nil, "sent from a folder r now shares")

        first.server.onRequest(nil)
        _ = await first.controller.sync(library: first.library)
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == nil)
        #expect(try Data(contentsOf: picture("one.png", of: first)) == Data("a map".utf8))
    }

    /// A manifest naming a commentary whose file is gone from the server
    /// installs nothing, so it holds back no first copy: `R`'s picture goes
    /// up all the same.
    @Test func aCommentaryTheManifestNamesButTheServerLacksHoldsNothingBack() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        #expect(await second.controller.sync(library: second.library))
        let gone = try CommentaryFixture.lamp(
            id: "gone", pictures: ["one.png"], in: second.root.appendingPathComponent("fixtures-gone", isDirectory: true)
        )
        try await second.library.install(from: gone)
        #expect(await second.controller.sync(library: second.library))
        #expect(first.server.data(at: "Commentaries/gone.lamp") != nil)
        first.server.remove("Commentaries/gone.lamp")

        try await publishThePicture(from: first)
    }

    /// A picture sent by a pass whose bundle write then failed is recorded
    /// here and named nowhere, and its next upload is `.ifAbsent` like a
    /// first copy's. It is held back as one while a commentary arrives:
    /// with its body gone from the server, the pass that installs `r` does
    /// not send it from the folder `R` and `r` then share.
    @Test func aPictureSentButNotNamedIsHeldBackAsAFirstCopy() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        struct Down: Error {}
        let bundle = LampSyncFolderLayout.bundlePath
        first.server.onRequest { request in
            if request.method == .put, request.path == bundle { throw Down() }
        }
        _ = await first.controller.sync(library: first.library)
        first.server.onRequest(nil)
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") != nil, "sent, and named nowhere")
        first.server.remove("CommentaryMedia/R/one.png")
        let other = try CommentaryFixture.lamp(
            id: "r", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures-r", isDirectory: true)
        )
        first.server.put(try Data(contentsOf: other), at: "Commentaries/r.lamp")
        let before = first.server.requests.count

        _ = await first.controller.sync(library: first.library)

        let sent = first.server.requests.dropFirst(before).filter { $0.method == .put && $0.path == "CommentaryMedia/R/one.png" }
        #expect(sent.isEmpty, "sent from the folder r now shares")
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == nil)
    }

    /// A picture whose fetch fails is the pass's failure for that picture
    /// alone: the commentary is installed and recorded, and the next pass
    /// brings the picture without fetching the commentary again.
    @Test func aPictureWhoseFetchFailsArrivesOnTheNextPass() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        struct Unreachable: Error {}
        second.server.onRequest { request in
            if request.path == "CommentaryMedia/R/one.png", request.method == .get || request.method == .streamedGet {
                throw Unreachable()
            }
        }

        _ = await second.controller.sync(library: second.library)
        #expect(!FileManager.default.fileExists(atPath: picture("one.png", of: second).path))
        #expect(try await second.library.installedModules().contains { $0.kind == .commentary && $0.id == "R" })
        #expect(moduleFetches(second.server) == 1)

        second.server.onRequest(nil)
        #expect(await second.controller.sync(library: second.library))
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(moduleFetches(second.server) == 1, "the commentary was fetched again")
    }

    // MARK: The settings, left alone

    /// A pass that sends a writing and changes no setting writes nothing to
    /// the defaults. Any write there wakes every view in the app that reads a
    /// setting, and a pass follows each autosave: the writing editor and the
    /// library window were drawn again at the end of every one, while the
    /// writer typed.
    @Test func aPassThatChangesNoSettingWritesNoDefaults() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.defaults.object(forKey: "sync.lastCompleted") != nil, "a pass has finished")
        for round in 1...2 {
            _ = try await harness.library.savePersonalDevotional(LampDevotional(
                id: "advent", moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Advent", content: "Typed in round \(round).", isEditable: true
            ))
            let writes = harness.server.writes.count
            let changes = Counter()
            let observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: harness.defaults, queue: nil
            ) { _ in _ = changes.next() }
            #expect(await harness.controller.sync(library: harness.library))
            NotificationCenter.default.removeObserver(observer)
            #expect(harness.server.writes.count > writes, "round \(round)'s writing went up")
            #expect(changes.next() - 1 == 0, "round \(round)'s pass wrote to the defaults")
        }
    }
}

/// No test reaches the owner's stored WebDAV password: the controller goes
/// to the keychain only through `SyncPasswords.keychain`, which only the app
/// passes.
struct SyncKeychainGuardTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every keychain call in the controller is inside the seam.
    @Test func theControllerReachesTheKeychainOnlyThroughTheSeam() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Sources/LampBibleMac/App/LibrarySyncController.swift"),
            encoding: .utf8
        )
        let start = try #require(source.range(of: "    static let keychain = SyncPasswords("))
        let end = try #require(source.range(of: "\n    )\n", range: start.upperBound..<source.endIndex))
        let seam = source[start.lowerBound..<end.upperBound]
        let outside = source.replacingOccurrences(of: seam, with: "")
        let calls = outside.components(separatedBy: "SyncSecretStore" + ".").count - 1
        #expect(calls == 0, "a keychain call outside `SyncPasswords.keychain`")
        #expect(seam.contains("SyncSecretStore" + ".readPassword()"))
    }

    /// No other test file names the keychain seam or the keychain store.
    @Test func noTestNamesTheKeychain() throws {
        let tests = repositoryRoot.appendingPathComponent("Tests", isDirectory: true)
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            // This file, which has to name them to look for them.
            .filter { $0.standardizedFileURL.path != URL(fileURLWithPath: #filePath).standardizedFileURL.path } ?? []
        #expect(!files.isEmpty)
        let forbidden = ["." + "keychain", "SyncSecret" + "Store"]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in forbidden {
                #expect(!text.contains(name), "\(file.lastPathComponent) names \(name)")
            }
        }
    }
}
