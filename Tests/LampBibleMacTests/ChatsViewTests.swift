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
    /// What the filter is remembered in.
    private let defaults = TemporaryDefaults("lamp.chats.")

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
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        let rows = try #require(list.matches)
        #expect(rows.map(\.id) == [.reader(newest), .reader(older)])
        // One that has gone on isn't opened at the passage before.
        let readers = rows.compactMap(\.reader)
        #expect(readers.count == 2 && readers.allSatisfy { list.reading(of: $0) == $0.summary.reading && $0.summary.reading != nil })
        list.reload()
        #expect(readers.allSatisfy { list.reading(of: $0) == nil })
        await list.load(root: libraryRoot)
        #expect(readers.allSatisfy { list.reading(of: $0) != nil })
        let row = try #require(rows.first).summary
        #expect(row.provider == "claude" && row.providerName == AIProviderCLI.claude.name && row.model == "opus")
        #expect(row.title == "Another provider")
        #expect(row.subtitle == "John 1:1")
        #expect(row.updatedAt == Date(timeIntervalSince1970: 1_797_432_060))
        let data = try JSONEncoder().encode(rows.map(\.summary))
        let phone = try JSONDecoder().decode([LampAgentRemoteChatSummary].self, from: data)
        #expect(phone.first?.reading?.verse == john)
        #expect(phone.last?.subtitle == "Psalms 23")
    }

    @Test func searchUsesOnlyTitlesAndPassagesAlreadyLoaded() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try chat("Gethsémané", at: 40_026_036, day: 1)
        let second = try chat("The opening words", at: john, day: 2)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        try FileManager.default.removeItem(at: libraryRoot)
        list.search = "  gethsemane "
        #expect(list.matches?.map(\.id) == [.reader(first)])
        list.search = "john 1:1"
        #expect(list.matches?.map(\.id) == [.reader(second)])
        list.search = "reply"
        #expect(list.matches?.isEmpty == true)
        list.search = "  "
        #expect(list.matches?.count == 2)
    }

    @Test func renameSurvivesReloadWithoutChangingTheConversation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try chat("Original question", at: nil, day: 1)
        let list = ChatsList(defaults: defaults.defaults)
        try await list.rename(id, to: "  The Word  ", root: libraryRoot)
        await list.load(root: libraryRoot)
        let chat = try #require(list.chats?.first?.summary)
        #expect(chat.title == "The Word")
        let chooser = ReaderChatWorkspaceStore.chats(libraryRootURL: libraryRoot, includeTitles: true)
        #expect(chooser.first?.title == "The Word")
        #expect(ReaderChatWorkspaceStore.titles(libraryRootURL: libraryRoot)[id] == "The Word")
        #expect(chat.reading == nil && chat.subtitle == nil)
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: workspace(id)).messages.first?.text == "Original question")
    }

    @Test func choosingAChatTakesItsTabToThePassageAndCoversTheTool() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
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
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        let row = try #require(list.chats?.first?.summary)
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
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        let chosen = (list.chats ?? []).compactMap(\.reader)
        try #require(chosen.map(\.id) == [id])
        KeptAgentChats.beginTurn(in: folder)
        #expect(await OpenReaderChats.delete(chosen, root: libraryRoot, trash: move).busy == [id])
        KeptAgentChats.endTurn(in: folder)
        OpenReaderChats.deleting.insert(id)
        #expect(await OpenReaderChats.delete(chosen, root: libraryRoot, trash: move).busy == [id])
        #expect(OpenReaderChats.deleting.remove(id) == id)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        try #require(OpenReaderChats.take(id, libraryRootURL: libraryRoot))
        defer { OpenReaderChats.release(id) }
        #expect(await OpenReaderChats.delete(chosen, root: libraryRoot, trash: move).ids.isEmpty)
        #expect(!OpenReaderChats.inUse.contains(id))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: trash).messages.first?.text == "Question")
        #expect(AgentChatChoicesStore.load(in: trash).value(for: AgentChatChoices.providerKey) == "codex")
    }

    // MARK: - Selecting

    /// A list of rows no file stands behind, in the order given.
    private func list(_ rows: [LampAgentRemoteChatSummary]) async -> ChatsList {
        let list = ChatsList(defaults: defaults.defaults, read: { _ in rows })
        await list.load(root: libraryRoot)
        return list
    }

    private nonisolated static func row(_ title: String, updatedAt: Date? = nil, id: UUID = UUID()) -> LampAgentRemoteChatSummary {
        .init(id: id.uuidString, title: title, kind: "reader", provider: "codex", providerName: "Codex",
              updatedAt: updatedAt, acceptsMessages: true)
    }

    private func titles(_ chats: [ListedReaderChat]) -> [String] { chats.map(\.title) }
    private func titles(_ chats: [ListedChat]?) -> [String] { (chats ?? []).map(\.title) }

    private func id(_ title: String, in list: ChatsList) throws -> UUID {
        try #require(list.chats?.first { $0.title == title }?.reader).id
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
        let kept = (list.chats ?? []).compactMap(\.reader).map {
            ReaderChatWorkspaceStore.Chat(id: $0.id, lastSpoken: $0.summary.updatedAt, holdsTranscript: true)
        }
        for age in ages {
            #expect(ReaderChatWorkspaceStore.scrubbable(from: kept, retention: age, heldBy: [], now: now)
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
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        list.startSelecting()
        list.selectAll()
        list.search = "bread"
        #expect(titles(list.selected) == ["Bread"])
        let asked = list.deletion(from: try #require(list.matches?.first?.reader))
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
        let list = ChatsList(defaults: defaults.defaults, read: { _ in rows.value })
        func read(_ now: [LampAgentRemoteChatSummary]) async {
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
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        for title in ["Chat 0", "Chat 1", "Chat 2"] { list.toggle(try id(title, in: list)) }
        // A row that isn't selected asks for itself alone.
        let other = try #require(list.chats?.first { $0.title == "Chat 3" }?.reader)
        #expect(titles(list.deletion(from: other).chats) == ["Chat 3"])
        let asked = list.deletion(from: try #require(list.selected.first))
        #expect(asked.title == "Delete 3 Chats?" && asked.message == "They will move to the Trash.")
        #expect([0, 1, 3].map(ChatDeletion.command) == ["Delete Chats…", "Delete 1 Chat…", "Delete 3 Chats…"])

        // With the alert up, one goes elsewhere, one is hidden and another is ticked.
        let gone = try id("Chat 0", in: list)
        try FileManager.default.removeItem(at: workspace(gone))
        #expect(!list.areGone(asked.chats))
        list.remove([gone])
        #expect(!list.areGone(asked.chats) && list.areGone(asked.chats.filter { $0.id == gone }))
        list.toggle(try id("Chat 3", in: list))
        list.search = "chat 3"
        let took = LockedRows<URL>([])
        #expect(await list.delete(asked, root: libraryRoot, trash: { url in
            took.value.append(url)
            try FileManager.default.removeItem(at: url)
        }) == .done)
        #expect(Set(took.value.map(\.lastPathComponent)) == Set(asked.chats.map(\.id.uuidString)).subtracting([gone.uuidString]))
        list.remove(Set(asked.chats.map(\.id)))
        // Nothing is left to ask about.
        #expect(list.areGone(asked.chats))
        await list.load(root: libraryRoot)
        #expect(titles(list.chats) == ["Chat 3"])
        #expect(titles(list.selected) == ["Chat 3"])
    }

    @Test func busyChatsAndThoseThatWontMoveStaySelected() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let free = try [chat("Free", at: nil, day: 1), chat("Free too", at: nil, day: 2)]
        let busy = try chat("Busy", at: nil, day: 3), stuck = try chat("Stuck", at: nil, day: 4)
        let list = ChatsList(defaults: defaults.defaults)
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
        #expect(titles(list.chats) == ["Stuck", "Busy"])
        #expect(titles(list.selected) == ["Stuck", "Busy"])
        // Nothing is announced where nothing went.
        let last = list.selected.filter { $0.id == stuck }
        #expect(await OpenReaderChats.delete(last, root: libraryRoot, trash: trash).ids == [stuck])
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
        let list = ChatsList(defaults: defaults.defaults, read: { sources in
            let rows = AgentRemoteHost.summaries(of: sources).map(\.summary)
            reads.value.append(rows.count)
            return rows
        })
        let page = ChatsWindow(ChatsPage(
            root: libraryRoot, writings: LibraryWritings(), open: { _, _ in }, openWriting: { _, _ in true }, heldKeys: { [] }, list: list
        ))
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
        let asked = Set(list.selected.map(\.id))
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
        #expect(titles(list.chats) == ["Chat 0"])
        #expect(!list.isSelecting)
    }

    /// Holds a read back until the test lets it go.
    private func heldList(_ rows: LockedRows<LampAgentRemoteChatSummary>) -> (list: ChatsList, begun: AsyncStream<Void>, letGo: DispatchSemaphore) {
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let letGo = DispatchSemaphore(value: 0)
        return (ChatsList(defaults: defaults.defaults, read: { _ in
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
        let list = ChatsList(defaults: defaults.defaults)
        let watching = OpenReaderChats.deleted.sink { list.remove($0) }
        defer { watching.cancel() }
        await list.load(root: libraryRoot)
        let asked = ChatDeletion(chats: try #require(list.chats).compactMap(\.reader))
        #expect(await list.delete(asked, root: libraryRoot, trash: move) == .done)
        await list.load(root: libraryRoot)
        #expect(list.chats?.isEmpty == true && list.areGone(asked.chats))

        try FileManager.default.moveItem(at: trash, to: folder)
        list.reload()
        await list.load(root: libraryRoot)
        #expect(titles(list.chats) == ["Back again"] && !list.areGone(asked.chats))
        #expect(await list.delete(asked, root: libraryRoot, trash: move) == .done)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: trash.path))
    }

    // MARK: - Used after it was chosen

    /// Where the chats a test deletes go.
    private func bin() throws -> @Sendable (URL) throws -> Void {
        let trash = root.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent(UUID().uuidString)) }
    }

    private func isThere(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: workspace(id).path) }

    private static let keptOne = ChatsList.Deletion.left(ChatFailure(
        title: "Couldn’t Delete 1 Chat", message: "1 chat was kept, because it was used after you chose it."
    ))

    @Test func howeverAChatWasTickedOneUsedSinceIsNotDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trash = try bin(), now = Date(timeIntervalSince1970: 1_797_000_000)
        let ways: [(String, (ChatsList, [UUID]) -> Void)] = [
            ("clicks", { list, ids in for id in ids { _ = list.click(id, holding: .command) } }),
            ("a range", { list, ids in
                _ = list.click(ids[0], holding: .command)
                _ = list.click(ids[1], holding: .shift)
            }),
            ("All", { list, _ in list.selectAll() }),
            ("an age", { list, _ in list.select(olderThan: .oneYear, now: now) }),
        ]
        for (way, tick) in ways {
            for isReadAgain in [false, true] {
                let used = try chat("Used", at: nil, day: -900), left = try chat("Left", at: nil, day: -800)
                let list = ChatsList(defaults: defaults.defaults)
                await list.load(root: libraryRoot)
                tick(list, [used, left])
                #expect(list.selection == [used, left], "\(way)")
                // Gone on with in another window.
                try chat("Used again", at: nil, day: -1, id: used)
                if isReadAgain {
                    await list.load(root: libraryRoot)
                    #expect(list.selection == [left], "\(way)")
                }
                let asked = ChatDeletion(chats: list.selected)
                let outcome = await list.delete(asked, root: libraryRoot, trash: trash)
                #expect(outcome == (isReadAgain ? .done : Self.keptOne), "\(way)")
                #expect(isThere(used) && !isThere(left), "\(way)")
                #expect(AgentChatTranscriptStore.load(providerID: "codex", in: workspace(used)).messages.first?.text == "Used again")
                // Not ticked any longer, and to be listed with its new date.
                #expect(!list.isSelecting && list.isCurrent == isReadAgain, "\(way)")
                try FileManager.default.removeItem(at: workspace(used))
            }
        }
    }

    @Test func aChatUsedWhileTheAlertIsUpIsKept() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trash = try bin(), id = try chat("Asked about", at: nil, day: 1)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        // From its own menu, nothing being selected.
        let asked = list.deletion(from: try #require(list.chats?.first?.reader))
        try chat("Used", at: nil, day: 2, id: id)
        // Though the list has it as it is now.
        await list.load(root: libraryRoot)
        #expect(await list.delete(asked, root: libraryRoot, trash: trash) == Self.keptOne)
        #expect(isThere(id) && !OpenReaderChats.deleting.contains(id))
        // Undone or begun anew, it isn't what was chosen either, whichever
        // way its date goes.
        await list.load(root: libraryRoot)
        let again = list.deletion(from: try #require(list.chats?.first?.reader))
        try chat("Earlier", at: nil, day: 0, id: id)
        #expect(await list.delete(again, root: libraryRoot, trash: trash) == Self.keptOne)
        try AgentChatTranscriptStore.save(.init(startedAt: Date(timeIntervalSince1970: 1_797_000_000)), providerID: "codex", in: workspace(id))
        #expect(await list.delete(again, root: libraryRoot, trash: trash) == Self.keptOne)
        #expect(isThere(id))
        // Chosen as it is, it goes.
        try chat("Used", at: nil, day: 2, id: id)
        await list.load(root: libraryRoot)
        let last = list.deletion(from: try #require(list.chats?.first?.reader))
        // A name is no use of it.
        try await list.rename(id, to: "Named", root: libraryRoot)
        #expect(await list.delete(last, root: libraryRoot, trash: trash) == .done)
        #expect(!isThere(id))
    }

    @Test func onlyTheChatsStillAsTheyWereChosenGo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trash = try bin()
        let going = try (1...3).map { try chat("Going \($0)", at: nil, day: $0) }
        let used = try chat("Used", at: nil, day: 4), damaged = try chat("Damaged", at: nil, day: 5)
        let halfRead = try chat("Half read", at: nil, day: 6), elsewhere = try chat("Gone elsewhere", at: nil, day: 7)
        // New Chat with a provider it was once had with isn't counted by the
        // list, and so isn't a use of it.
        try AgentChatTranscriptStore.save(
            .init(startedAt: .distantFuture), providerID: AgentChatWireProvider.claude.rawValue, in: workspace(going[0])
        )
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        list.selectAll()
        #expect(list.selection?.count == 7)
        #expect(list.selected.first { $0.id == going[0] }?.lastUse == Date(timeIntervalSince1970: 1_797_000_000 + 86_400 + 60))
        let asked = ChatDeletion(chats: list.selected)

        try chat("Used", at: nil, day: 8, id: used)
        try Data("not a transcript".utf8).write(to: AgentChatTranscriptStore.url(providerID: "codex", in: workspace(damaged)))
        try Data("nor this".utf8).write(to: AgentChatTranscriptStore.url(providerID: "claude", in: workspace(halfRead)))
        try FileManager.default.removeItem(at: workspace(elsewhere))
        #expect(await list.delete(asked, root: libraryRoot, trash: trash) == .left(ChatFailure(
            title: "Couldn’t Delete 3 Chats", message: """
                1 chat was kept, because it was used after you chose it.

                2 chats were kept, because Lamp couldn’t read when they were last used.
                """
        )))
        #expect(going.allSatisfy { !isThere($0) } && [used, damaged, halfRead].allSatisfy(isThere))
        #expect(list.selection == [damaged, halfRead] && !list.isCurrent)
        #expect(OpenReaderChats.deleting.isDisjoint(with: asked.chats.map(\.id)))
    }

    @Test func aChatThatHadGoneIsPassedOverInSilence() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trash = try bin(), id = try chat("Gone", at: nil, day: 1)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        list.selectAll()
        try FileManager.default.removeItem(at: workspace(id))
        #expect(await list.delete(ChatDeletion(chats: list.selected), root: libraryRoot, trash: trash) == .done)
        #expect(!list.isCurrent && !list.isSelecting)
        // One whose folder is there, with no transcript in it, hasn't gone.
        #expect(AgentRemoteHost.lastUse(ofReaderChat: id, root: libraryRoot) == .missing)
        try FileManager.default.createDirectory(at: workspace(id), withIntermediateDirectories: true)
        #expect(AgentRemoteHost.lastUse(ofReaderChat: id, root: libraryRoot) == .unreadable)
    }

    @Test func aSecondDeleteIsRefusedWhileOneIsUnderWay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try chat("First", at: nil, day: 1), second = try chat("Second", at: nil, day: 2)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot)
        func asking(_ id: UUID) -> ChatDeletion { ChatDeletion(chats: (list.chats ?? []).compactMap(\.reader).filter { $0.id == id }) }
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

    // MARK: - Writing chats

    private func writing(_ id: String, _ title: String, _ content: String = "") -> LampDevotional {
        LampDevotional(id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
                       title: title, content: content, isEditable: true)
    }

    private func writings(_ list: [LampDevotional]) async throws -> LibraryWritings {
        let writings = LibraryWritings()
        try await writings.read(quiet: false) { list }
        return writings
    }

    private func writingWorkspace(_ id: String) -> URL {
        LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: id)
    }

    /// What a writing's assistant was asked with one provider.
    private func ask(_ question: String, in writing: String, day: Int, provider: AgentChatWireProvider = .codex) throws {
        let date = Date(timeIntervalSince1970: 1_797_000_000 + Double(day * 86_400))
        try AgentChatTranscriptStore.save(
            .init(startedAt: date, messages: [.init(role: .user, text: question, date: date)]),
            providerID: provider.rawValue, in: writingWorkspace(writing)
        )
    }

    private nonisolated static func writingRow(_ title: String, id: String, updatedAt: Date? = nil) -> LampAgentRemoteChatSummary {
        .init(id: "writing:" + id, title: "What was asked", subtitle: title, kind: "writing", writingID: id, provider: "codex",
              providerName: "Codex", updatedAt: updatedAt, acceptsMessages: true)
    }

    @Test func readerAndWritingChatsAreOneListNewestFirst() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let late = try chat("Late", at: john, day: 3), early = try chat("Early", at: nil, day: 1)
        // Going on with Codex, though Claude was spoken to last.
        try ask("With Codex", in: "grace", day: 0)
        try ask("With Claude", in: "grace", day: 4, provider: .claude)
        try AgentChatChoicesStore.save(AgentChatChoices([AgentChatChoices.providerKey: "codex"]), in: writingWorkspace("grace"))
        try ask("No name yet", in: "a/b", day: 2)
        try ask("Its writing was deleted", in: "deleted", day: 5)
        try FileManager.default.createDirectory(at: writingWorkspace("silent"), withIntermediateDirectories: true)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot, writings: try await writings([
            writing("a/b", ""), writing("grace", "On Grace"), writing("silent", "Silent"), writing("new", "New"),
        ]))
        #expect(list.matches?.map(\.id) == [
            .writing(LampExactID("grace")), .reader(late), .writing(LampExactID("a/b")), .reader(early),
        ])
        #expect(titles(list.matches) == ["On Grace", "Late", "Untitled", "Early"])
        #expect(list.matches?.first?.summary.provider == "codex")
    }

    @Test func theFilterIsRememberedAndAnUnknownOneIsAll() async throws {
        let rows = [Self.row("reader"), Self.writingRow("writing", id: "w")]
        let list = await list(rows)
        #expect(list.filter == .all && titles(list.matches) == ["reader", "writing"])
        list.filter = .reader
        #expect(titles(list.matches) == ["reader"])
        list.filter = .writing
        #expect(titles(list.matches) == ["writing"])
        #expect(ChatsList(defaults: defaults.defaults).filter == .writing)

        // Selecting lists reader chats, and Done goes back.
        list.startSelecting()
        #expect(list.shownFilter == .reader && titles(list.matches) == ["reader"])
        #expect(ChatsList(defaults: defaults.defaults).filter == .writing)
        list.endSelecting()
        #expect(list.shownFilter == .writing && titles(list.matches) == ["writing"])

        defaults.defaults.set("sermon", forKey: ChatFilter.settingKey)
        #expect(ChatsList(defaults: defaults.defaults).filter == .all)
    }

    @Test func aSearchFindsAWritingByItsTitleAlone() async {
        let list = await list([Self.row("Bread of life"), Self.writingRow("Bread and wine", id: "w")])
        func found(_ words: String) -> [String] {
            list.search = words
            return titles(list.matches)
        }
        #expect(found("bread") == ["Bread of life", "Bread and wine"])
        #expect(found("wine") == ["Bread and wine"])
        #expect(found("asked").isEmpty && found("writing").isEmpty && found("codex").isEmpty)
        list.filter = .reader
        #expect(found("bread") == ["Bread of life"] && found("wine").isEmpty)
    }

    @Test func nothingToListIsSaidForWhatItIs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let list = ChatsList(defaults: defaults.defaults)
        #expect(list.isWaiting)
        // The library hasn't read its writings yet.
        await list.load(root: libraryRoot, writings: LibraryWritings())
        #expect(list.isWaiting)
        list.filter = .reader
        #expect(!list.isWaiting && list.missing == .all)
        list.filter = .writing
        await list.load(root: libraryRoot, writings: try await writings([]))
        #expect(!list.isWaiting && list.missing == .all)

        let readers = await self.list([Self.row("reader")])
        await readers.load(root: libraryRoot, writings: try await writings([]))
        readers.filter = .writing
        #expect(!readers.isWaiting && readers.missing == .writing && readers.hasReaderChats)
        readers.filter = .all
        readers.search = "nowhere"
        #expect(readers.matches?.isEmpty == true && readers.missing == nil)
        let written = await self.list([Self.writingRow("writing", id: "w")])
        written.filter = .reader
        #expect(written.missing == .reader && !written.hasReaderChats)
    }

    @Test func aWritingsChatIsNeverSelectedOrDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // A writing may go by a reader chat's own id.
        let shared = try chat("First", at: nil, day: 4), second = try chat("Second", at: nil, day: 1)
        for (id, day) in [(shared.uuidString, 3), ("between", 2)] {
            try ask("Asked", in: id, day: day)
            try Data("A source".utf8).write(to: writingWorkspace(id).appendingPathComponent("source.md"))
        }
        let held = try await writings([writing(shared.uuidString, "Same id"), writing("between", "Between")])
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot, writings: held)
        #expect(titles(list.matches) == ["First", "Same id", "Between", "Second"])

        // By a range over them, by All and by age.
        #expect(list.click(shared, holding: []))
        #expect(!list.click(second, holding: .shift))
        #expect(list.selection == [shared, second])
        list.endSelecting()
        list.toggle(shared)
        #expect(titles(list.selected) == ["First"])
        list.selectNone()
        list.selectAll()
        #expect(list.selection == [shared, second])
        list.select(olderThan: .twoWeeks, now: .distantFuture)
        #expect(list.selection == [shared, second])
        #expect(ChatsList.ages.allSatisfy { list.chats(olderThan: $0, now: .distantFuture).map(\.id) == [shared, second] })

        list.filter = .writing
        #expect(titles(list.matches) == ["First", "Second"])
        list.selectAll()
        let took = LockedRows<URL>([])
        let asked = ChatDeletion(chats: list.selected)
        #expect(await list.delete(asked, root: libraryRoot, trash: { url in
            took.value.append(url)
            try FileManager.default.removeItem(at: url)
        }) == .done)
        #expect(Set(took.value) == [workspace(shared), workspace(second)])
        list.remove([shared, second])
        #expect(titles(list.chats) == ["Same id", "Between"])
        await list.load(root: libraryRoot, writings: held)
        #expect(titles(list.matches) == ["Same id", "Between"] && !list.isSelecting)
        for id in [shared.uuidString, "between"] {
            #expect(try String(contentsOf: writingWorkspace(id).appendingPathComponent("source.md"), encoding: .utf8) == "A source")
        }

        // Not one of them can be made into a chat that is deleted.
        #expect(ListedReaderChat(Self.writingRow("Same id", id: shared.uuidString)) == nil)
        var named = Self.writingRow("Same id", id: shared.uuidString)
        named.id = shared.uuidString
        #expect(ListedReaderChat(named) == nil && ListedChat(named)?.reader == nil)
        named.kind = "a later kind"
        #expect(ListedChat(named) == nil)
    }

    @Test func aSavedChangeInEitherKindOfChatReadsTheListAgain() {
        let list = ChatsList(defaults: defaults.defaults)
        func change(in workspace: URL) -> Int {
            let before = list.revision
            list.changed(in: workspace.standardizedFileURL.path, root: libraryRoot)
            return list.revision - before
        }
        #expect(change(in: writingWorkspace("writing")) == 1)
        #expect(change(in: workspace(UUID())) == 1)
        #expect(change(in: libraryRoot.appendingPathComponent("AgentWorkspaces/ReaderBackup/chat")) == 0)
        #expect(change(in: LampWritingWorkspace.url(libraryRootURL: root.appendingPathComponent("Other"), writingID: "writing")) == 0)
        list.changed(in: nil, root: libraryRoot)
        #expect(list.revision == 2)
    }

    @Test func onlyAClicksKeysCount() throws {
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8
        ))
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
        #expect(ChatsContent.keys(of: click) == .command)
        #expect(ChatsContent.keys(of: key).isEmpty && ChatsContent.keys(of: nil).isEmpty)
    }

    // MARK: - In a window

    @Test func aWritingsRowOpensItWithItsAssistantWhateverKeysAreHeld() async throws {
        let list = await list([Self.row("Reader"), Self.writingRow("Writing", id: "a/b")])
        var asked: [String] = [], isThere = true, selects = false, stillWanted: [Bool] = []
        var held: NSEvent.ModifierFlags = [], opened = 0
        let page = ChatsWindow(ChatsContent(
            list: list, root: libraryRoot, open: { _, _ in opened += 1 },
            openWriting: { chat, isWanted in
                asked.append(chat.writingID)
                if selects {
                    list.startSelecting()
                    list.endSelecting()
                }
                stillWanted.append(isWanted())
                return isThere
            },
            heldKeys: { held }
        ))
        defer { page.close() }
        await page.turn(5)
        for (count, keys) in [NSEvent.ModifierFlags(), .command, .shift].enumerated() {
            held = keys
            try page.click(NSPoint(x: 300, y: 170), keys)
            try await page.settle("the click asks for the writing") { asked.count > count }
            await page.turn(3)
        }
        #expect(asked == ["a/b", "a/b", "a/b"])
        #expect(opened == 0 && !list.isSelecting && list.isCurrent)
        // One that has gone is read away.
        isThere = false
        try page.click(NSPoint(x: 300, y: 170))
        try await page.settle("the list is to be read again") { !list.isCurrent }
        // Selecting chats meanwhile was asked for later, whether or not it
        // is still going on.
        selects = true
        try page.click(NSPoint(x: 300, y: 170))
        try await page.settle("the click asks for the writing") { asked.count == 5 }
        #expect(stillWanted == [true, true, true, true, false])
    }

    /// A library with one of the person's own writings and one of an
    /// installed module's, and what choosing their chats has shown.
    private func opening() async throws -> (model: LibraryModel, opening: ListedWritingOpening) {
        let model = try await library().model
        _ = try await model.savePersonalDevotional(writing("lent", "Lent", "One."))
        _ = try await model.savePersonalDevotional(writing("advent", "Advent", "One."))
        let own = model.devotionals
        try await model.writings.read(quiet: false) { [installed("lent", "A copy"), installed("psalms", "Psalms")] + own }
        return (model, ListedWritingOpening())
    }

    private nonisolated func installed(_ id: String, _ title: String) -> LampDevotional {
        LampDevotional(id: id, moduleID: "installed", moduleName: "Installed", title: title, content: "", isEditable: false)
    }

    @Test func aWritingsChatOpensTheWritingOnlyWhileItIsThere() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, opening) = try await opening()
        var shown: [WritingDestination] = []
        func opens(_ id: String, isEditable: Bool = true) async throws -> Bool {
            await opening.open(try listed(id, isEditable), in: model, isWanted: { true }, show: { shown.append($0) })
        }
        #expect(try await opens("lent"))
        #expect(try await opens("psalms", isEditable: false))
        let own = LampExactID(LampPersonalModule.writing.id)
        #expect(shown == [
            WritingDestination(id: LampExactID("lent"), module: own, showsAssistant: true),
            WritingDestination(id: LampExactID("psalms"), module: LampExactID("installed"), showsAssistant: false),
        ])
        // Deleted, and the list not told yet.
        try await model.library.deletePersonalDevotional(id: "advent")
        #expect(model.devotionals.contains { $0.id == "advent" })
        #expect(try await !opens("advent"))
        #expect(try await !opens("never"))
        #expect(shown.count == 2 && !model.devotionals.contains { $0.id == "advent" })
        // Nor does an installed copy open in the place of one's own.
        try await model.library.deletePersonalDevotional(id: "lent")
        #expect(try await !opens("lent"))
        #expect(shown.count == 2 && model.devotionals.map(\.title) == ["A copy", "Psalms"])
    }

    @Test func aWritingTheLibraryCantReadIsNotOpened() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // A file where the library's folder should be.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: libraryRoot)
        let model = LibraryModel(
            library: LampLibrary(rootURL: libraryRoot), defaults: defaults.defaults, agentApplicationSupportURL: nil
        )
        try await model.writings.read(quiet: false) { [writing("lent", "Lent")] }
        await #expect(throws: (any Error).self) { try await model.library.heldWriting(id: "lent") }
        var shown = 0
        let isThere = await ListedWritingOpening().open(
            try listed("lent"), in: model, isWanted: { true }, show: { _ in shown += 1 }
        )
        #expect(!isThere && shown == 0)
        // Nothing says it has gone.
        #expect(model.devotionals.map(\.id) == ["lent"])
    }

    /// The chat of a writing, as its row has it.
    private func listed(_ id: String, _ isEditable: Bool = true) throws -> ListedWritingChat {
        var row = Self.writingRow(id, id: id)
        row.acceptsMessages = isEditable
        return try #require(ListedWritingChat(row))
    }

    @Test func whatIsAskedForLaterComesBeforeAWritingStillBeingLookedFor() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, opening) = try await opening()
        var shown: [String] = [], isWanted = true
        func open(_ id: String) async throws -> Bool {
            await opening.open(try listed(id), in: model, isWanted: { isWanted }, show: { shown.append($0.id.string) })
        }
        /// Chooses the chat of "lent", and starts `next` while the library is
        /// asked: both are queued here at once, so nothing the library
        /// answers can come between them.
        func chooseLent(then next: @escaping @MainActor () async throws -> Void = {}) async throws {
            let choice = Task { try await open("lent") }
            let after = Task { try await next() }
            let isThere = try await choice.value
            #expect(isThere)
            try await after.value
        }
        try await chooseLent {
            let isThere = try await open("advent")
            #expect(isThere)
        }
        #expect(shown == ["advent"])
        try await chooseLent { opening.forget() }
        #expect(shown == ["advent"])
        try await chooseLent { isWanted = false }
        #expect(shown == ["advent"])
        isWanted = true
        try await chooseLent()
        #expect(shown == ["advent", "lent"])
    }

    @Test func theRowThatStartsSelectingStaysInView() async throws {
        let rows = (0..<20).map { Self.writingRow("Writing \($0)", id: "\($0)") } + (0..<20).map { Self.row("Reader \($0)") }
        let list = await list(rows)
        let page = ChatsWindow(ChatsContent(list: list, root: libraryRoot, open: { _, _ in }, openWriting: { _, _ in true }, heldKeys: { .command }))
        defer { page.close() }
        /// Where the list's rows are, once all of them have a place.
        func rowHeight() -> CGFloat { ((page.scroll?.documentView?.frame.height ?? 0) - 6) / CGFloat(list.matches?.count ?? 1) }
        try await page.settle("the rows are drawn") { rowHeight() > 40 }
        let scroll = try #require(page.scroll)
        // The first of the reader chats at the top.
        try await page.settle("the list is scrolled") {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 6 + 20 * rowHeight()))
            scroll.reflectScrolledClipView(scroll.contentView)
            return scroll.documentVisibleRect.minY > 19.5 * rowHeight()
        }
        await page.turn(5)
        try page.click(NSPoint(x: 300, y: 230), .command)
        try await page.settle("the row is selected") { list.selected.count == 1 }
        await page.turn(20)
        let clicked = try #require(list.selected.first)
        let index = try #require(list.matches?.firstIndex { $0.id == .reader(clicked.id) })
        #expect(list.matches?.count == 20 && index < 5)
        let shown = try #require(page.scroll).documentVisibleRect, height = rowHeight()
        let top = 6 + CGFloat(index) * height
        #expect(shown.minY <= top + 1 && shown.maxY >= top + height - 2, "row \(index) at \(top), shown \(shown)")
    }

    /// The library's own list of writings, with a page on it, and how often
    /// the page has read its chats.
    private func library() async throws -> (model: LibraryModel, list: ChatsList, reads: LockedRows<Int>) {
        let model = LibraryModel(
            library: LampLibrary(rootURL: libraryRoot), defaults: defaults.defaults, agentApplicationSupportURL: nil
        )
        let reads = LockedRows<Int>([])
        let list = ChatsList(defaults: defaults.defaults, read: { sources in
            let rows = AgentRemoteHost.summaries(of: sources).map(\.summary)
            reads.value.append(rows.count)
            return rows
        })
        return (model, list, reads)
    }

    private func page(_ model: LibraryModel, _ list: ChatsList) -> ChatsPage {
        ChatsPage(root: libraryRoot, writings: model.writings, open: { _, _ in }, openWriting: { _, _ in true }, heldKeys: { [] }, list: list)
    }

    @Test func anAutosavedWritingNeitherReadsNorDrawsTheListAndANameDoes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, list, reads) = try await library()
        for id in ["advent", "lent"] {
            _ = try await model.savePersonalDevotional(writing(id, id.capitalized, "One."))
            try ask("Asked", in: id, day: id == "lent" ? 1 : 2)
        }
        let window = ChatsWindow(page(model, list))
        defer { window.close() }
        try await window.settle("the list is read") { list.isCurrent && titles(list.chats) == ["Advent", "Lent"] }
        await window.turn(20)
        let before = reads.value.count, revision = list.revision

        // Whether anything the page reads as it draws has changed.
        let page = page(model, list)
        let redraws = LockedRows<Int>([])
        withObservationTracking {
            _ = page.body
            _ = ChatsContent(list: list, root: libraryRoot, open: { _, _ in }, openWriting: { _, _ in true }).body
        } onChange: { redraws.value.append(1) }
        let published = model.writings.revision
        for words in ["Two.", "Three.", "Four."] {
            _ = try await model.savePersonalDevotional(writing("lent", "Lent", words))
        }
        await window.turn(20)
        #expect(model.writings.revision == published + 3)
        #expect(reads.value.count == before && list.revision == revision, "read \(reads.value.count - before) times")
        #expect(redraws.value.isEmpty)

        _ = try await model.savePersonalDevotional(writing("lent", "Holy Week", "Four."))
        try await window.settle("a new name is listed") { titles(list.chats) == ["Advent", "Holy Week"] }
        #expect(redraws.value.count == 1 && list.revision == revision + 1)
        try await model.deletePersonalDevotional(id: "advent")
        try await window.settle("a deleted writing's chat goes") { titles(list.chats) == ["Holy Week"] }
        #expect(list.revision == revision + 2)
    }

    @Test func aWritingAndAnInstalledCopyOfItAreOneChatThePersonsOwn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let composed = "caf\u{e9}", decomposed = "cafe\u{301}"
        for id in ["lent", composed, decomposed, "psalms"] { try ask("Asked", in: id, day: 1) }
        let own = [writing("lent", "Lent"), writing(composed, "Composed"), writing(decomposed, "Decomposed")]
        let copies = [installed("lent", "A copy"), installed("psalms", "Psalms")]
        for listed in [copies + own, own + copies] {
            let list = ChatsList(defaults: defaults.defaults)
            await list.load(root: libraryRoot, writings: try await writings(listed))
            #expect(titles(list.chats).sorted() == ["Composed", "Decomposed", "Lent", "Psalms"])
            // Only one's own can be asked anything.
            #expect(list.chats?.filter { !$0.summary.acceptsMessages }.map(\.title) == ["Psalms"])
            // And the copy's name is no reason to read them again.
            let revision = list.revision
            list.writingsChanged(listed.map { $0.title == "A copy" ? installed("lent", "Another") : $0 })
            #expect(list.revision == revision)
            list.writingsChanged(listed.map { $0.title == "Lent" ? writing("lent", "Holy Week") : $0 })
            #expect(list.revision == revision + 1)
            // With one's own gone, the copy that has its name is another row.
            await list.load(root: libraryRoot, writings: try await writings(listed.map { $0.title == "A copy" ? installed("lent", "Lent") : $0 }))
            #expect(list.isCurrent)
            list.writingsChanged([installed("lent", "Lent")] + listed.filter { $0.id != "lent" })
            #expect(!list.isCurrent)
        }
    }

    /// The age of a chat goes by when it was last spoken in, so one gone on
    /// with in another window can't wait for its reply to count.
    @Test func aQuestionAnUndoAndNewChatReachTheListAtOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try chat("Old", at: nil, day: -10_000), then = Date(timeIntervalSince1970: 1_797_000_000 - 9_900 * 86_400)
        let (model, list, reads) = try await library()
        let place = ChatsPlace(libraryRoot)
        struct Kept: View {
            let place: ChatsPlace
            let page: ChatsPage
            var body: some View { page.environment(\.isPlaceShown, place.isShown) }
        }
        let window = ChatsWindow(Kept(place: place, page: page(model, list)))
        defer { window.close() }
        try await window.settle("the list is read") { list.isCurrent }
        list.select(olderThan: .twoWeeks, now: then)
        #expect(list.selection == [old])
        list.selectNone()
        // Nothing is read while the place is out of view, so the list stays
        // as the change leaves it.
        place.isShown = false
        await window.turn(5)

        let asking = workspace(old).standardizedFileURL.path
        var changes = 0, ends = 0
        let watching = [
            NotificationCenter.default.publisher(for: .lampChatConversationChanged)
                .sink { if ($0.object as? URL)?.standardizedFileURL.path == asking { changes += 1 } },
            NotificationCenter.default.publisher(for: .lampChatTurnFinished)
                .sink { if ($0.object as? AgentChatTurnEnd)?.workspace.standardizedFileURL.path == asking { ends += 1 } },
        ]
        defer { watching.forEach { $0.cancel() } }
        let assistant = NativeAgentChatModel(provider: .codex, workspace: workspace(old), mode: .writing)
        assistant.load()
        let finish = root.appendingPathComponent("finish")
        assistant.executableForTesting = try longReply(until: finish).path
        assistant.isAIFeaturesOn = { true }
        let sending = Task { await assistant.send("Go on", contextualPrompt: "Go on", inConversation: assistant.conversationID) }
        try await waitUntil { assistant.arrivingReply.contains("word 60") }
        await window.turn(5)
        // Said once, though the reply has come in sixty pieces.
        #expect(assistant.isRunning && changes == 1 && ends == 0)
        #expect(!list.isCurrent)
        list.select(olderThan: .twoWeeks, now: then)
        #expect(list.selection == [])

        // Read before the reply has ended, the chat is no longer old.
        let before = reads.value.count
        place.isShown = true
        try await window.settle("the list is read during the reply") { reads.value.count > before && list.isCurrent }
        #expect(assistant.isRunning)
        list.select(olderThan: .twoWeeks, now: then)
        #expect(list.selection == [] && titles(list.chats) == ["Old"])
        try Data().write(to: finish)
        #expect(await sending.value)
        #expect(changes == 1 && ends == 1)

        try await window.settle("the reply's end is read") { list.isCurrent }
        let question = try #require(assistant.messages.last { $0.isSender })
        var revision = list.revision
        #expect(assistant.revert(turns: [question.id]))
        #expect(!assistant.revert(turns: [question.id]))
        try await window.settle("the undo is heard") { list.revision > revision && list.isCurrent }
        #expect(changes == 2 && list.revision == revision + 1)
        revision = list.revision
        assistant.clearConversation()
        try await window.settle("New Chat is heard") { list.revision > revision && list.isCurrent }
        #expect(changes == 3 && list.revision == revision + 1 && ends == 1)
        #expect(list.chats?.isEmpty == true)
    }

    /// Codex's app server, faked: a reply of sixty pieces that ends once
    /// `finish` is there.
    private func longReply(until finish: URL) throws -> URL {
        let script = root.appendingPathComponent("codex")
        try [
            "#!/bin/sh",
            #"[ "$1" = "app-server" ] || exit 0"#,
            #"read -r l; echo '{"id":1,"result":{}}'"#,
            #"read -r l"#,
            #"read -r l; echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}'"#,
            #"read -r l; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"i=1; while [ $i -le 60 ]; do echo "{\"method\":\"item/agentMessage/delta\",\"params\":{\"itemId\":\"m1\",\"delta\":\"word $i \"}}"; i=$((i+1)); done"#,
            // Not left waiting by a test that ended early.
            "while [ ! -f '\(finish.path)' ]; do kill -0 $PPID && [ -d '\(root.path)' ] || exit 1; sleep 0.05; done",
            #"echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Done.","phase":"final_answer"}}}'"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}'"#,
            #"while read -r l; do :; done; exit 0"#,
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    @Test func aLibraryWithNoWritingsStopsTheWaitForThem() async throws {
        let list = ChatsList(defaults: defaults.defaults, read: { _ in [] }), writings = LibraryWritings()
        let window = ChatsWindow(ChatsPage(
            root: libraryRoot, writings: writings, open: { _, _ in }, openWriting: { _, _ in true }, heldKeys: { [] }, list: list
        ))
        defer { window.close() }
        try await window.settle("the list is read") { list.isCurrent }
        #expect(list.isWaiting)
        // It publishes nothing, since nothing changed.
        try await writings.read(quiet: true) { [] }
        #expect(writings.revision == 0)
        try await window.settle("there is nothing to wait for") { !list.isWaiting }
    }

    @Test func whateverChangesAChatReadsTheListAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, list, reads) = try await library()
        let place = ChatsPlace(libraryRoot)
        struct Kept: View {
            let place: ChatsPlace
            let page: ChatsPage
            var body: some View { page.environment(\.isPlaceShown, place.isShown) }
        }
        _ = try await model.savePersonalDevotional(writing("lent", "Lent", "One."))
        let window = ChatsWindow(Kept(place: place, page: page(model, list)))
        defer { window.close() }
        /// What the list has once it was read again for a change that asks for it.
        func rereads(_ what: String, _ change: () throws -> Void) async throws -> [String] {
            try await window.settle("the list is up to date before \(what)") { list.isCurrent }
            await window.turn(5)
            let before = reads.value.count
            try change()
            try await window.settle(what) { reads.value.count > before && list.isCurrent }
            return titles(list.chats)
        }
        func ends(_ workspace: URL, _ asker: LampWritingOpens.Asker) {
            AgentChatTurnEnd.post(asker: asker, workspace: workspace, mayOpen: false)
        }
        let lent = writingWorkspace("lent"), reader = UUID()
        #expect(try await rereads("a reply in a writing's chat") {
            try ask("Asked", in: "lent", day: 2)
            ends(lent, .writing(workspace: lent))
        } == ["Lent"])
        #expect(try await rereads("a reply in a reader chat") {
            try chat("Reader", at: nil, day: 1, id: reader)
            ends(workspace(reader), .readerChat(reader))
        } == ["Lent", "Reader"])
        _ = try await rereads("a writing chat's model") {
            try AgentChatChoicesStore.save(AgentChatChoices([
                AgentChatChoices.providerKey: "codex", AgentChatModelChoice.defaultsKey(.codex): "gpt-6"
            ]), in: lent)
        }
        #expect(list.chats?.first?.summary.model == "gpt-6")
        place.isShown = false
        await window.turn(5)
        // Something nothing announces.
        let last = try #require(list.chats?.first?.summary.updatedAt)
        try ask("Asked from another Mac", in: "lent", day: 3)
        await window.turn(5)
        #expect(list.chats?.first?.summary.updatedAt == last)
        place.isShown = true
        try await window.settle("the place shown again") { list.chats?.first?.summary.updatedAt.map { $0 > last } == true }
        let assistant = NativeAgentChatModel(provider: .codex, workspace: lent, mode: .writing)
        assistant.load()
        #expect(!assistant.messages.isEmpty)
        #expect(try await rereads("New Chat in the writing") { assistant.clearConversation() } == ["Reader"])

        // Another library's chats are not this one's.
        let revision = list.revision, other = root.appendingPathComponent("Other/AgentWorkspaces/Writing/lent")
        ends(other, .writing(workspace: other))
        await window.turn(20)
        #expect(list.revision == revision)
    }

    @Test func aClickOpensAChatUnlessChatsAreBeingSelected() async throws {
        let rows = ["First", "Second", "Third"].map { Self.row($0) }
        let list = await list(rows)
        var opened: [UUID] = []
        var held: NSEvent.ModifierFlags = []
        let page = ChatsWindow(ChatsContent(
            list: list, root: libraryRoot, open: { id, _ in opened.append(id) }, openWriting: { _, _ in true }, heldKeys: { held }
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
            var body: some View { ChatsView(root: place.root, writings: place.writings, open: { id, _ in open(id) }, openWriting: { _, _ in true }, heldKeys: { [] }) }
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
        for (id, day) in [("advent", 5), ("grace", 2)] { try ask("Tighten the opening", in: id, day: day) }
        try AgentChatChoicesStore.save(AgentChatChoices([
            AgentChatChoices.providerKey: "claude", AgentChatModelChoice.defaultsKey(.claude): "opus"
        ]), in: writingWorkspace("grace"))
        try ask("Check the references", in: "grace", day: 2, provider: .claude)
        let list = ChatsList(defaults: defaults.defaults)
        await list.load(root: libraryRoot, writings: try await writings([
            writing("advent", "Waiting for the morning: four readings for Advent"), writing("grace", ""),
        ]))
        try #require(list.chats?.count == 7)
        func draw(_ name: String, _ shown: ChatsList? = nil, width: CGFloat = 760) async throws {
            for dark in [false, true] {
                try await EditableModuleListsTests().capture(
                    // The app's accent, which a test process doesn't have.
                    ChatsContent(list: shown ?? list, root: libraryRoot, open: { _, _ in }, openWriting: { _, _ in true }, heldKeys: { [] })
                        .tint(Color(nsColor: NSColor(LampColorRole.accent.color))),
                    size: CGSize(width: width, height: 480), dark: dark,
                    to: output.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
        }
        for filter in [ChatFilter.all, .writing] {
            list.filter = filter
            for width in [760, 520] { try await draw("\(filter)-\(width)", width: CGFloat(width)) }
        }
        list.filter = .all
        list.startSelecting()
        try await draw("selecting-none")
        for row in try #require(list.matches).compactMap(\.reader).prefix(3) { list.toggle(row.id) }
        for width in [760, 520] { try await draw("selecting-\(width)", width: CGFloat(width)) }
        let empty = ChatsList(defaults: defaults.defaults, read: { _ in [] })
        await empty.load(root: libraryRoot, writings: try await writings([]))
        try await draw("no-chats", empty)
        let readers = ChatsList(defaults: defaults.defaults, read: { _ in [Self.row("Reader")] })
        await readers.load(root: libraryRoot, writings: try await writings([]))
        readers.filter = .writing
        try await draw("no-writing-chats", readers)
    }
}

private extension ChatsList {
    /// Reads a library that holds no writings.
    func load(root: URL) async { await load(root: root, writings: LibraryWritings()) }
}

/// The library a page shows the chats of.
@MainActor @Observable
private final class ChatsPlace {
    var root: URL
    var isShown = true
    let writings = LibraryWritings()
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

    /// The list's scroll view.
    var scroll: NSScrollView? {
        var views = [window.contentView].compactMap { $0 }
        while let view = views.popLast() {
            if let scroll = view as? NSScrollView { return scroll }
            views += view.subviews
        }
        return nil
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
