import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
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
        await #expect(throws: CocoaError.self) {
            try await OpenReaderChats.delete(id, root: libraryRoot, trash: move)
        }
        KeptAgentChats.endTurn(in: folder)
        try #require(OpenReaderChats.take(id, libraryRootURL: libraryRoot))
        defer { OpenReaderChats.release(id) }
        try await OpenReaderChats.delete(id, root: libraryRoot, trash: move)
        #expect(!OpenReaderChats.inUse.contains(id))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(AgentChatTranscriptStore.load(providerID: "codex", in: trash).messages.first?.text == "Question")
        #expect(AgentChatChoicesStore.load(in: trash).value(for: AgentChatChoices.providerKey) == "codex")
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
        for dark in [false, true] {
            try await EditableModuleListsTests().capture(
                ChatsContent(list: list, root: libraryRoot, open: { _, _ in }),
                size: CGSize(width: 760, height: 480), dark: dark,
                to: output.appendingPathComponent(dark ? "chats-dark.png" : "chats.png"))
        }
    }
}
