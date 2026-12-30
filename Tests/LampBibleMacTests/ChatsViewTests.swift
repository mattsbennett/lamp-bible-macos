import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// One at a time: every list hears of each chat deleted, whoever deleted it.
@MainActor @Suite(.serialized)
struct ChatsViewTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var libraryRoot: URL { root.appendingPathComponent("Library", isDirectory: true) }
    private let john = 43_001_001

    private func workspace(_ id: UUID) -> URL {
        ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: libraryRoot, chatID: id)
    }

    @discardableResult
    private func chat(
        _ question: String, at reference: Int?, day: Int, provider: AgentChatWireProvider = .codex,
        model: String = "gpt-5", id: UUID = UUID()
    ) throws -> UUID {
        let date = Date(timeIntervalSince1970: 1_797_000_000 + Double(day * 86_400))
        let turn = UUID()
        var events: [AgentChatTranscript.Event] = [
            .init(id: turn, turn: turn, date: date, kind: AgentChatTranscript.Event.said, role: .user, text: question)
        ]
        if let reference {
            let chapter = reference / 1_000 * 1_000
            let reading = LampAgentRemoteReading(
                verse: chapter == reference ? nil : reference, chapter: chapter, translationID: "T"
            )
            events.append(try #require(ReaderChatWorkspaceStore.passageEvent(reading, turn: turn, at: date)))
        }
        let transcript = AgentChatTranscript(
            startedAt: date,
            messages: [.init(id: turn, role: .user, text: question, date: date),
                       .init(role: .assistant, text: "A reply", date: date.addingTimeInterval(60))],
            events: events
        )
        try AgentChatTranscriptStore.save(transcript, providerID: provider.rawValue, in: workspace(id))
        try AgentChatChoicesStore.save(AgentChatChoices([
            AgentChatChoices.providerKey: provider.rawValue, AgentChatModelChoice.defaultsKey(provider): model,
            AgentChatEffortChoice.defaultsKey(provider): ""
        ]), in: workspace(id))
        return id
    }

    @Test func onlyReaderChoicesInThisLibraryReloadTheList() {
        let list = ChatsList()
        func save(in workspace: URL) {
            let note = Notification(name: AgentChatChoicesStore.saved, object: workspace.standardizedFileURL.path)
            list.choicesSaved(note, root: libraryRoot)
        }

        save(in: LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: "writing"))
        #expect(list.revision == 0)
        save(in: libraryRoot.appendingPathComponent("AgentWorkspaces/ReaderBackup/chat"))
        #expect(list.revision == 0)
        save(in: workspace(UUID()))
        #expect(list.revision == 1)
    }

    @Test func newestActivityAcrossProvidersAndTheSameReaderRowsAsThePhone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let newest = try chat("Later question", at: john, day: 5)
        try chat("Another provider", at: 45_008_000, day: 1, provider: .claude, model: "opus", id: newest)
        let older = try chat("Shepherd", at: 19_023_000, day: 3)
        try FileManager.default.createDirectory(at: workspace(UUID()), withIntermediateDirectories: true)
        try AgentChatTranscriptStore.save(
            .init(messages: [.init(role: .user, text: "Writing", date: .distantFuture)]), providerID: "codex",
            in: LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: "writing")
        )
        let list = ChatsList()
        await list.load(root: libraryRoot)
        let rows = try #require(list.matches)
        #expect(rows.map(\.id) == [newest.uuidString, older.uuidString])
        // One that has gone on isn't opened at the passage before.
        #expect(rows.allSatisfy { list.reading(of: $0) == $0.reading && $0.reading != nil })
        list.reload()
        #expect(rows.allSatisfy { list.reading(of: $0) == nil })
        await list.load(root: libraryRoot)
        #expect(rows.allSatisfy { list.reading(of: $0) != nil })
        let row = try #require(rows.first { $0.id == newest.uuidString })
        #expect(row.provider == "claude" && row.providerName == AIProviderCLI.claude.name && row.model == "opus")
        #expect(row.title == "Another provider")
        #expect(row.subtitle == "John 1:1")
        #expect(row.updatedAt == Date(timeIntervalSince1970: 1_797_432_060))
        let data = try JSONEncoder().encode(rows)
        let phone = try JSONDecoder().decode([LampAgentRemoteChatSummary].self, from: data)
        #expect(phone.first?.reading?.verse == john)
        #expect(phone.last?.subtitle == "Psalms 23")
    }

    @Test func searchUsesOnlyTitlesAndPassagesAlreadyLoaded() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try chat("Gethsémané", at: 40_026_036, day: 1)
        let second = try chat("The opening words", at: john, day: 2)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        try FileManager.default.removeItem(at: libraryRoot)
        list.search = "  gethsemane "
        #expect(list.matches?.map(\.id) == [first.uuidString])
        list.search = "john 1:1"
        #expect(list.matches?.map(\.id) == [second.uuidString])
        list.search = "reply"
        #expect(list.matches?.isEmpty == true)
        list.search = "  "
        #expect(list.matches?.count == 2)
    }

    @Test func renameSurvivesReloadWithoutChangingTheConversation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try chat("Original question", at: nil, day: 1)
        let list = ChatsList()
        try await list.rename(id, to: "  The Word  ", root: libraryRoot)
        await list.load(root: libraryRoot)
        let chat = try #require(list.chats?.first)
        #expect(chat.title == "The Word")
        let chooser = ReaderChatWorkspaceStore.chats(libraryRootURL: libraryRoot, includeTitles: true)
        #expect(chooser.first?.title == "The Word")
        #expect(ReaderChatWorkspaceStore.titles(libraryRootURL: libraryRoot)[id] == "The Word")
        #expect(chat.reading == nil && chat.subtitle == nil)
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: workspace(id)).messages.first?.text == "Original question")
    }

    @Test func choosingAChatTakesItsTabToThePassageAndCoversTheTool() async throws {
        let defaults = TemporaryDefaults("lamp.chats.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: libraryRoot)
        _ = try await library.install(from: ModuleMediaFixture.translation(id: "T", in: root))
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: root)
        await model.refreshNow()
        let chapter = try await library.chapter(moduleID: "T", bookNumber: 43, chapterNumber: 1)
        let capture = ReaderChatTurns.capture(
            book: chapter.book, chapter: 1, translation: try #require(model.translations.first),
            selectedVerse: john, selection: nil, chapterVerses: chapter.verses,
            policy: ReaderChatTurns.currentAccessPolicy(libraryModel: model), libraryModel: model
        )
        #expect(capture.reading == .init(verse: john, chapter: 43_001_000, translationID: "T"))
        let id = try chat("Opening", at: capture.reading.verse, day: 1)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        let row = try #require(list.chats?.first)
        let reader = ReaderWorkspace()
        reader.openReference(1_001_001, translationID: "Another")
        let pane = StudyPaneState(defaults: defaults.defaults, scrollDefaults: defaults.defaults)
        pane.tool = "verse"
        var tabs = ReaderTabCollection()
        let left = OpenReaderChats.start(libraryRootURL: libraryRoot)
        defer {
            OpenReaderChats.release(left)
            OpenReaderChats.release(id)
        }
        tabs.updateSelected(chatID: left)
        var selection = LibrarySection.chats
        func open(_ reading: LampAgentRemoteReading?) {
            OpenReaderChats.open(
                id, reading: reading, tabs: &tabs, reader: reader, pane: pane, model: model,
                leave: OpenReaderChats.release, select: { selection = $0 }
            )
        }
        open(row.reading)
        #expect(selection == .reader)
        #expect(tabs.selectedTab?.chatID == id && !OpenReaderChats.inUse.contains(left))
        #expect(reader.currentLocation == ReaderLocation(translationID: "T", bookNumber: 43, chapterNumber: 1, verseReference: john))
        #expect(pane.column == .chat && tabs.selectedTab?.sidebar.pane == .chat)
        pane.closeChat()
        #expect(pane.column == .study && pane.tool == "verse")
        open(.init(chapter: 43_001_000, translationID: "T"))
        #expect(reader.selectedVerseReference == nil)
        open(nil)
        #expect(reader.currentLocation == ReaderLocation(translationID: "T", bookNumber: 43, chapterNumber: 1))
    }

    @Test func aiOffHidesChatsAndReturnsAStoredSelectionToReader() {
        let selected = LibrarySelection.section(.chats)
        #expect(!AIFeatures.defaultValue)
        #expect(!LibrarySection.groups(aiEnabled: false).flatMap(\.places).contains(.chats))
        let work = LibrarySection.groups(aiEnabled: true).first { $0.id == .myWork }
        #expect(work?.places.contains(.chats) == true)
        #expect(selected.gated(aiEnabled: false) == .section(.reader))
        #expect(selected.gated(aiEnabled: true) == selected)
        #expect(LibrarySelection.section(.bibles).gated(aiEnabled: false) == .section(.bibles))
    }

    @Test func deleteMovesTheWholeWorkspaceToTrashAndRefusesAnActiveTurn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try chat("Question", at: john, day: 1)
        let folder = workspace(id)
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        let move: @Sendable (URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: trash) }
        KeptAgentChats.beginTurn(in: folder)
        #expect(await OpenReaderChats.delete([id], root: libraryRoot, trash: move).busy == [id])
        KeptAgentChats.endTurn(in: folder)
        OpenReaderChats.deleting.insert(id)
        #expect(await OpenReaderChats.delete([id], root: libraryRoot, trash: move).busy == [id])
        #expect(OpenReaderChats.deleting.remove(id) == id)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        try #require(OpenReaderChats.take(id, libraryRootURL: libraryRoot))
        defer { OpenReaderChats.release(id) }
        #expect(await OpenReaderChats.delete([id], root: libraryRoot, trash: move).ids.isEmpty)
        #expect(!OpenReaderChats.inUse.contains(id))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: trash).messages.first?.text == "Question")
        #expect(AgentChatChoicesStore.load(in: trash).value(for: AgentChatChoices.providerKey) == "codex")
    }

    // MARK: - Selecting

    /// A list of rows no file stands behind, in the order given.
    private func list(_ rows: [ChatsList.Chat]) async -> ChatsList {
        let list = ChatsList(read: { _, _ in rows })
        await list.load(root: libraryRoot)
        return list
    }

    private nonisolated static func row(_ title: String, updatedAt: Date? = nil, id: UUID = UUID()) -> ChatsList.Chat {
        .init(id: id.uuidString, title: title, kind: "reader", provider: "codex", providerName: "Codex",
              updatedAt: updatedAt, acceptsMessages: true)
    }

    private func titles(_ chats: [ChatsList.Chat]) -> [String] { chats.map(\.title) }

    private func id(_ title: String, in list: ChatsList) throws -> UUID {
        try #require(list.chats?.first { $0.title == title }.flatMap { UUID(uuidString: $0.id) })
    }

    @Test func anAgeSelectsWhatSettingsWouldLetGo() async throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000), day = 86_400.0
        let ages = ChatsList.ages
        #expect(ages.map(\.days) == [14, 30, 60, 182, 365])
        let list = await list([
            Self.row("fresh", updatedAt: now), Self.row("exactly", updatedAt: now - 14 * day),
            Self.row("just over", updatedAt: now - 14 * day - 1), Self.row("old", updatedAt: now - 400 * day),
            Self.row("undated"),
        ])
        list.toggle(try id("fresh", in: list))
        list.select(olderThan: .twoWeeks, now: now)
        #expect(titles(list.selected) == ["just over", "old"])
        #expect(ages.map { titles(list.chats(olderThan: $0, now: now)) } == [["just over", "old"]] + Array(repeating: ["old"], count: 4))
        #expect(list.chats(olderThan: .forever, now: now).isEmpty)
        // By the rule that lets go of old chats at launch.
        let kept = try (list.chats ?? []).map {
            ReaderChatWorkspaceStore.Chat(id: try #require(UUID(uuidString: $0.id)), lastSpoken: $0.updatedAt, holdsTranscript: true)
        }
        for age in ages {
            #expect(ReaderChatWorkspaceStore.scrubbable(from: kept, retention: age, heldBy: [], now: now).map(\.uuidString)
                == list.chats(olderThan: age, now: now).map(\.id))
        }
        // Of those shown.
        list.search = "old"
        list.select(olderThan: .twoWeeks, now: now)
        list.search = ""
        #expect(titles(list.selected) == ["old"])
    }

    @Test func clicksOpenToggleOrSelectARangeInTheOrderShown() async throws {
        let list = await list(["a1", "b", "a2", "a3", "c", "a4"].map { Self.row($0) })
        func click(_ title: String, _ keys: NSEvent.ModifierFlags = []) throws -> Bool {
            list.click(try id(title, in: list), holding: keys)
        }
        #expect(try click("b") && !list.isSelecting)
        // From the row last clicked, up or down, whatever that click did.
        #expect(try !click("a3", .shift))
        #expect(titles(list.selected) == ["b", "a2", "a3"])
        #expect(try !click("a2"))
        #expect(try !click("a1", .shift))
        #expect(titles(list.selected) == ["a1", "b", "a2", "a3"])
        list.endSelecting()
        #expect(!list.isSelecting && list.selected.isEmpty)
        // With no row clicked, the one alone.
        #expect(try !click("c", .shift))
        #expect(titles(list.selected) == ["c"])
        list.endSelecting()
        #expect(try !click("a1", .command))
        #expect(titles(list.selected) == ["a1"])
        // Rows a search hides aren't in the range.
        list.search = "a"
        #expect(try !click("a4", .shift))
        list.search = ""
        #expect(titles(list.selected) == ["a1", "a2", "a3", "a4"])
        #expect(try !click("a1", .command) && !click("a2"))
        #expect(titles(list.selected) == ["a3", "a4"])
        list.selectNone()
        #expect(list.isSelecting && list.selected.isEmpty)
        list.selectAll()
        #expect(list.selected.count == 6)
    }

    @Test func aChatTheSearchHidesIsNeitherCountedNorDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shown = try chat("Bread", at: nil, day: 1), hidden = try chat("Water", at: nil, day: 2)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        list.startSelecting()
        list.selectAll()
        list.search = "bread"
        #expect(titles(list.selected) == ["Bread"])
        let asked = list.deletion(from: try #require(list.matches?.first))
        #expect(asked.title == "Delete Chat?" && asked.message == "“Bread” will move to the Trash.")
        #expect(await list.delete(asked, root: libraryRoot, trash: { try FileManager.default.removeItem(at: $0) }) == .done)
        #expect(!FileManager.default.fileExists(atPath: workspace(shown).path))
        #expect(FileManager.default.fileExists(atPath: workspace(hidden).path))
        // Still selected, and there to be seen once the search is cleared.
        list.search = ""
        #expect(titles(list.selected) == ["Water"])
    }

    @Test func rowsThatLeaveAreNoLongerSelectedAndRowsThatArriveAreNot() async {
        let first = Self.row("first"), second = Self.row("second"), third = Self.row("third")
        let rows = LockedRows([first, second])
        let list = ChatsList(read: { _, _ in rows.value })
        func read(_ now: [ChatsList.Chat]) async {
            rows.value = now
            await list.load(root: libraryRoot)
        }
        await list.load(root: libraryRoot)
        list.startSelecting()
        list.selectAll()
        await read([third, second])
        #expect(titles(list.selected) == ["second"])
        await read([first, second, third])
        #expect(titles(list.selected) == ["second"])
        // With no chats there is no Done to press.
        await read([])
        #expect(!list.isSelecting)
    }

    @Test func whatIsConfirmedIsWhatGoes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for day in 0..<4 { try chat("Chat \(day)", at: nil, day: day) }
        let list = ChatsList()
        await list.load(root: libraryRoot)
        for title in ["Chat 0", "Chat 1", "Chat 2"] { list.toggle(try id(title, in: list)) }
        // A row that isn't selected asks for itself alone.
        let other = try #require(list.chats?.first { $0.title == "Chat 3" })
        #expect(titles(list.deletion(from: other).chats) == ["Chat 3"])
        let asked = list.deletion(from: try #require(list.selected.first))
        #expect(asked.title == "Delete 3 Chats?" && asked.message == "They will move to the Trash.")
        #expect([0, 1, 3].map(ChatDeletion.command) == ["Delete Chats…", "Delete 1 Chat…", "Delete 3 Chats…"])

        // With the alert up, one goes elsewhere, one is hidden and another is ticked.
        let gone = try id("Chat 0", in: list)
        try FileManager.default.removeItem(at: workspace(gone))
        #expect(!list.areGone(asked.chats))
        list.remove([gone])
        #expect(!list.areGone(asked.chats) && list.areGone(asked.chats.filter { $0.id == gone.uuidString }))
        list.toggle(try id("Chat 3", in: list))
        list.search = "chat 3"
        let took = LockedRows<URL>([])
        #expect(await list.delete(asked, root: libraryRoot, trash: { url in
            took.value.append(url)
            try FileManager.default.removeItem(at: url)
        }) == .done)
        #expect(Set(took.value.map(\.lastPathComponent)) == Set(asked.chats.map(\.id)).subtracting([gone.uuidString]))
        list.remove(Set(asked.chats.compactMap { UUID(uuidString: $0.id) }))
        // Nothing is left to ask about.
        #expect(list.areGone(asked.chats))
        await list.load(root: libraryRoot)
        #expect(titles(list.chats ?? []) == ["Chat 3"])
        #expect(titles(list.selected) == ["Chat 3"])
    }

    @Test func busyChatsAndThoseThatWontMoveStaySelected() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let free = try [chat("Free", at: nil, day: 1), chat("Free too", at: nil, day: 2)]
        let busy = try chat("Busy", at: nil, day: 3), stuck = try chat("Stuck", at: nil, day: 4)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        list.startSelecting()
        list.selectAll()
        // Open in tabs: one that goes and one that won't.
        for id in [free[0], stuck] { try #require(OpenReaderChats.take(id, libraryRootURL: libraryRoot)) }
        defer { for id in [free[0], stuck] { OpenReaderChats.release(id) } }
        KeptAgentChats.beginTurn(in: workspace(busy))
        let trash: @Sendable (URL) throws -> Void = { url in
            if url.lastPathComponent == stuck.uuidString {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "It is locked."])
            }
            try FileManager.default.removeItem(at: url)
        }
        var announced: [Set<UUID>] = []
        let watching = OpenReaderChats.deleted.sink { ids in
            announced.append(ids)
            // Those that went are let go of, and nothing takes one up yet.
            #expect(OpenReaderChats.inUse.isDisjoint(with: ids) && OpenReaderChats.deleting.isSuperset(of: ids))
        }
        defer { watching.cancel() }
        let outcome = await list.delete(ChatDeletion(chats: list.selected), root: libraryRoot, trash: trash)
        KeptAgentChats.endTurn(in: workspace(busy))
        #expect(outcome == .left(ChatFailure(title: "Couldn’t Delete 2 Chats", message: """
            1 chat is busy. Wait for it to finish before deleting it.

            1 chat couldn’t move to the Trash. It is locked.
            """)))
        #expect(announced == [Set(free)])
        #expect(OpenReaderChats.inUse.contains(stuck))
        #expect(FileManager.default.fileExists(atPath: workspace(stuck).path))
        #expect(OpenReaderChats.deleting.isDisjoint(with: free + [busy, stuck]))
        #expect(!list.isDeleting)
        await list.load(root: libraryRoot)
        #expect(titles(list.chats ?? []) == ["Stuck", "Busy"])
        #expect(titles(list.selected) == ["Stuck", "Busy"])
        // Nothing is announced where nothing went.
        #expect(await OpenReaderChats.delete([stuck], root: libraryRoot, trash: trash).ids == [stuck])
        #expect(announced.count == 1)
        // Once they can go, nothing is left to select.
        #expect(await list.delete(ChatDeletion(chats: list.selected), root: libraryRoot, trash: {
            try FileManager.default.removeItem(at: $0)
        }) == .done)
        #expect(!list.isSelecting)
    }

    @Test func manyDeletedAreOneReadOfTheList() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for day in 0..<30 { try chat("Chat \(day)", at: nil, day: day) }
        let reads = LockedRows<Int>([])
        let list = ChatsList(read: { root, provider in
            let rows = AgentRemoteHost.readerSummaries(root: root, appProviderID: provider).map(\.summary)
            reads.value.append(rows.count)
            return rows
        })
        let page = ChatsWindow(ChatsPage(root: libraryRoot, open: { _, _ in }, heldKeys: { [] }, list: list))
        defer { page.close() }
        try await page.settle("the list is read") { list.chats?.count == 30 }
        try await page.settle("that read is counted") { !reads.value.isEmpty }
        let before = reads.value.count
        var announced: [Set<UUID>] = []
        let watching = OpenReaderChats.deleted.sink { announced.append($0) }
        defer { watching.cancel() }
        list.startSelecting()
        list.selectAll()
        list.toggle(try id("Chat 0", in: list))
        let asked = Set(list.selected.compactMap { UUID(uuidString: $0.id) })
        _ = await list.delete(ChatDeletion(chats: list.selected), root: libraryRoot, trash: {
            try FileManager.default.removeItem(at: $0)
        })
        try await page.settle("the list is read again") { reads.value.count > before }
        await page.turn(20)
        #expect(reads.value.dropFirst(before).allSatisfy { $0 == 1 }, "\(reads.value)")
        // Announced once, and once is one read asked for.
        #expect(asked.count == 29 && announced == [asked])
        let revision = list.revision
        list.remove(asked)
        #expect(list.revision == revision + 1)
        #expect(titles(list.chats ?? []) == ["Chat 0"])
        #expect(!list.isSelecting)
    }

    /// Holds a read back until the test lets it go.
    private func heldList(_ rows: LockedRows<ChatsList.Chat>) -> (list: ChatsList, begun: AsyncStream<Void>, letGo: DispatchSemaphore) {
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let letGo = DispatchSemaphore(value: 0)
        return (ChatsList(read: { _, _ in
            begin.yield()
            letGo.wait()
            return rows.value
        }), begun, letGo)
    }

    @Test func anAgeWaitsForTheListToBeReadAgain() async throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000), old = now - 400 * 86_400
        let chat = UUID()
        let stays = Self.row("stays", updatedAt: old)
        let rows = LockedRows([Self.row("goes on", updatedAt: old, id: chat), stays])
        let (list, begun, letGo) = heldList(rows)
        letGo.signal()
        await list.load(root: libraryRoot)
        list.startSelecting()
        #expect(list.isCurrent && list.chats(olderThan: .oneYear, now: now).count == 2)

        // Gone on with just now, which the list has yet to read.
        rows.value = [Self.row("goes on", updatedAt: now, id: chat), stays]
        list.reload()
        #expect(!list.isCurrent)
        list.select(olderThan: .oneYear, now: now)
        #expect(list.selected.isEmpty)
        let load = Task { await list.load(root: libraryRoot) }
        var reads = begun.makeAsyncIterator()
        for _ in 0..<2 { await reads.next() }
        list.select(olderThan: .oneYear, now: now)
        #expect(list.selected.isEmpty)
        letGo.signal()
        await load.value
        #expect(list.isCurrent)
        list.select(olderThan: .oneYear, now: now)
        #expect(titles(list.selected) == ["stays"])
    }

    @Test func aChatPutBackFromTheTrashCanBeDeletedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try chat("Back again", at: nil, day: 1), folder = workspace(id)
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        let move: @Sendable (URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: trash) }
        let list = ChatsList()
        let watching = OpenReaderChats.deleted.sink { list.remove($0) }
        defer { watching.cancel() }
        await list.load(root: libraryRoot)
        let asked = ChatDeletion(chats: try #require(list.chats))
        #expect(await list.delete(asked, root: libraryRoot, trash: move) == .done)
        await list.load(root: libraryRoot)
        #expect(list.chats?.isEmpty == true && list.areGone(asked.chats))

        try FileManager.default.moveItem(at: trash, to: folder)
        list.reload()
        await list.load(root: libraryRoot)
        #expect(titles(list.chats ?? []) == ["Back again"] && !list.areGone(asked.chats))
        #expect(await list.delete(asked, root: libraryRoot, trash: move) == .done)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    @Test func aSecondDeleteIsRefusedWhileOneIsUnderWay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try chat("First", at: nil, day: 1), second = try chat("Second", at: nil, day: 2)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        func asking(_ id: UUID) -> ChatDeletion { ChatDeletion(chats: (list.chats ?? []).filter { $0.id == id.uuidString }) }
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let letGo = DispatchSemaphore(value: 0)
        let one = asking(first), other = asking(second)
        let deleting = Task {
            await list.delete(one, root: libraryRoot, trash: { _ in
                begin.yield()
                letGo.wait()
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "It is locked."])
            })
        }
        var moves = begun.makeAsyncIterator()
        await moves.next()
        let move: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
        #expect(list.isDeleting)
        #expect(await list.delete(other, root: libraryRoot, trash: move) == .refused)
        #expect(list.isDeleting && FileManager.default.fileExists(atPath: workspace(second).path))
        letGo.signal()
        #expect(await deleting.value == .left(ChatFailure(
            title: "Couldn’t Delete 1 Chat", message: "1 chat couldn’t move to the Trash. It is locked."
        )))
        #expect(await list.delete(other, root: libraryRoot, trash: move) == .done)
    }

    @Test func everyTabOnADeletedChatClosesItAndForgetsIt() throws {
        let gone = [UUID(), UUID()], kept = UUID()
        var tabs = ReaderTabCollection()
        let pool = ReaderTabPool()
        pool.claimFirst(for: tabs.selectedID, plan: .constant(nil))
        for (index, chat) in (gone + [kept]).enumerated() {
            if index > 0 { pool.show(tabs.addBlank()) }
            tabs.updateSelected(chatID: chat)
            pool.currentStudyPane.column = .chat
        }
        OpenReaderChats.close(Set(gone), in: &tabs, of: pool)
        #expect(tabs.tabs.map(\.chatID) == [nil, nil, kept])
        #expect(tabs.tabs.map { pool.studyPane(for: $0.id)?.column } == [.study, .study, .chat])
    }

    // MARK: - In a window

    @Test func aClickOpensAChatUnlessChatsAreBeingSelected() async throws {
        let rows = ["First", "Second", "Third"].map { Self.row($0) }
        let list = await list(rows)
        var opened: [UUID] = []
        var held: NSEvent.ModifierFlags = []
        let page = ChatsWindow(ChatsContent(
            list: list, root: libraryRoot, open: { id, _ in opened.append(id) }, heldKeys: { held }
        ))
        defer { page.close() }
        let ids = rows.compactMap { UUID(uuidString: $0.id) }
        // Under the search field, one below another.
        func click(_ row: Int, _ keys: NSEvent.ModifierFlags = []) async throws {
            let before = (opened, list.selection)
            held = keys
            try page.click(NSPoint(x: 300, y: 110 + 60 * CGFloat(row)), keys)
            // SwiftUI may run the button on a later turn.
            try await page.settle("the click on row \(row) does something") { (opened, list.selection) != before }
            await page.turn(3)
        }
        await page.turn(5)
        try await click(1)
        #expect(opened == [ids[1]] && !list.isSelecting)
        try await click(0, .command)
        #expect(titles(list.selected) == ["First"])
        try await click(2)
        #expect(titles(list.selected) == ["First", "Third"])
        try await click(0)
        #expect(titles(list.selected) == ["Third"])
        try await click(1, .shift)
        #expect(titles(list.selected) == ["First", "Second", "Third"])
        #expect(opened == [ids[1]])
        // Pressed until the page has drawn the button that takes it.
        try await page.settle("Escape ends it") {
            page.escape()
            return !list.isSelecting
        }
        try await click(2)
        #expect(opened == [ids[1], ids[2]])
    }

    @Test func anotherLibraryHasNothingSelected() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        struct Page: View {
            let place: ChatsPlace
            let open: (UUID) -> Void
            // The application's last event may be another suite's, with keys held.
            var body: some View { ChatsView(root: place.root, open: { id, _ in open(id) }, heldKeys: { [] }) }
        }
        try chat("The same chat", at: nil, day: 1)
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.copyItem(at: libraryRoot, to: other)
        let place = ChatsPlace(libraryRoot)
        var opened: [UUID] = []
        let page = ChatsWindow(Page(place: place) { opened.append($0) })
        defer { page.close() }
        func click() throws { try page.click(NSPoint(x: 300, y: 110)) }
        /// Whether a click opens the chat, clicking until one does or the page has had its turns.
        func opens(within turns: Int) async throws -> Bool {
            opened = []
            for _ in 0..<turns where opened.isEmpty {
                try click()
                await page.turn(3)
            }
            return !opened.isEmpty
        }
        #expect(try await opens(within: 700))
        // The Select button.
        try page.click(NSPoint(x: 700, y: 35))
        await page.turn(5)
        #expect(try await !opens(within: 10))
        place.root = other
        #expect(try await opens(within: 700))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_CHATS_CAPTURE"] != nil))
    func chatsDrawOffScreen() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_CHATS_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try chat("Why does John begin with the Word?", at: john, day: 4)
        try chat("The shepherd and the host", at: 19_023_000, day: 3, provider: .claude, model: "sonnet")
        try chat("Where does Paul quote Isaiah in this chapter?", at: 45_015_012, day: 2, model: "")
        try chat("Bread in the wilderness", at: 2_016_004, day: 1, provider: .claude, model: "opus")
        try chat("How do the two accounts differ?", at: nil, day: 0)
        let list = ChatsList()
        await list.load(root: libraryRoot)
        try #require(list.chats?.count == 5)
        #expect(list.chats?.first?.subtitle == "John 1:1")
        func draw(_ name: String, width: CGFloat = 760) async throws {
            for dark in [false, true] {
                try await EditableModuleListsTests().capture(
                    // The app's accent, which a test process doesn't have.
                    ChatsContent(list: list, root: libraryRoot, open: { _, _ in }, heldKeys: { [] })
                        .tint(Color(nsColor: NSColor(LampColorRole.accent.color))),
                    size: CGSize(width: width, height: 480), dark: dark,
                    to: output.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
        }
        try await draw("chats")
        try await draw("chats-520", width: 520)
        list.startSelecting()
        try await draw("selecting-none")
        for row in try #require(list.chats).prefix(3) { list.toggle(try #require(UUID(uuidString: row.id))) }
        for width in [760, 520] { try await draw("selecting-\(width)", width: CGFloat(width)) }
    }
}

/// The library a page shows the chats of.
@MainActor @Observable
private final class ChatsPlace {
    var root: URL
    init(_ root: URL) { self.root = root }
}

/// What a closure off the main actor reads or adds to.
private final class LockedRows<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [Value]
    init(_ rows: [Value]) { self.rows = rows }
    var value: [Value] {
        get { lock.withLock { rows } }
        set { lock.withLock { rows = newValue } }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &rows
        }
    }
}

/// The Chats page in a window off screen.
@MainActor
private final class ChatsWindow {
    private let window: NSWindow

    init(_ view: some View) {
        let size = CGSize(width: 760, height: 480)
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.showOffScreen()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func turn(_ count: Int = 1) async {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
    }

    func settle(_ what: String, until isDone: () -> Bool) async throws {
        for _ in 0..<2_000 where !isDone() { await turn() }
        try #require(isDone(), "\(what)")
    }

    /// Clicks at a point measured from the top left.
    func click(_ point: NSPoint, _ keys: NSEvent.ModifierFlags = []) throws {
        let height = try #require(window.contentView).bounds.height
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: keys,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
        }
    }

    func escape() {
        guard let press = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ) else { return }
        window.sendEvent(press)
    }
}
