import SwiftUI
import LampModuleKit
import Foundation
import LampBibleMacSupport
import LampCore
import Testing
@testable import LampBibleMac

@MainActor
struct StudyPinnedItemTests {
    private let first = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "a", title: "Bethany")
    private let second = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "b", title: "Lazarus")
    private let location = ReaderLocation(translationID: "bible", bookNumber: 43, chapterNumber: 11)

    @Test func pinOffsetsSurviveBackAndRecreatingTheTab() throws {
        let temporary = TemporaryDefaults("lamp.pin.scroll.")
        defer { temporary.remove() }
        func fresh() -> StudyPaneState {
            StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        }
        let tab = UUID()
        let pane = fresh()
        pane.scrollMemory.track(tab: tab)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1000))
        let a = try #require(first.dictionaryPlace).scrollPassage
        let b = try #require(second.dictionaryPlace).scrollPassage
        pane.pinBesideReader(first)
        pane.scrollMemory.register(scroll, passage: a)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 125))
        pane.apply(.follow(second))
        pane.scrollMemory.register(scroll, passage: b)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 350))
        pane.scrollMemory.saveCurrent()

        var sidebar = ReaderTabSidebar()
        sidebar.setStudyPane(pane.study, isOpen: true)
        let restored = fresh()
        restored.adopt(sidebar, defaultTool: "notes")
        let memory = restored.scrollMemory
        #expect(!memory.prepare(tab: UUID()))
        #expect(memory.prepare(tab: tab))
        scroll.contentView.scroll(to: .zero)
        memory.register(scroll, passage: b)
        memory.restoreIfReady()
        #expect(scroll.contentView.bounds.minY == 350)
        restored.apply(.back)
        memory.register(scroll, passage: a)
        memory.restoreIfReady()
        #expect(scroll.contentView.bounds.minY == 125)
        memory.forget(tab: tab)
        #expect(!memory.prepare(tab: tab))
    }

    @Test func entryColorsFollowTheTarget() {
        let entry = LampDictionaryLink(key: "Bethany")
        #expect(entry.entryColor(in: .dictionary) == .lampLink)
        #expect(entry.entryColor(in: .lexicon) == .lampOriginalLanguage)
        #expect(LampDictionaryLink(key: "G26").entryColor(in: .dictionary) == .lampOriginalLanguage)
    }

    @Test func concurrentRequestsShareOneIndexRead() async throws {
        let index = DictionaryCatalog.MergedIndex()
        let gate = AsyncStream<Void>.makeStream()
        var reads = 0
        let load: @MainActor @Sendable () async -> LampDictionaryIndex = {
            reads += 1
            for await _ in gate.stream {}
            return LampDictionaryIndex([])
        }
        let firstRead = await index.read { await load() }
        let secondRead = await index.read { await load() }
        gate.continuation.finish()
        _ = try await firstRead.value
        _ = try await secondRead.value
        #expect(reads == 1)
    }

    @Test func partialIndexKeepsItsNoticeWithoutRescanning() async throws {
        let index = DictionaryCatalog.MergedIndex()
        let source = LampDictionarySource(moduleID: "missing", name: "Missing", isHeadword: true)
        var reads = 0
        let load: @MainActor @Sendable () async throws -> LampDictionaryIndex = {
            reads += 1
            return try await LampDictionaryIndex.load([source], entries: { _, _ in nil }, page: { _, _ in nil })
        }
        for _ in 0..<2 {
            let result = try await index.read { try await load() }.value
            #expect(result.unreadable == [source.id])
        }
        #expect(reads == 1)
    }

    @Test func lexiconRetriesFailedCatalogOnAppearance() async {
        let catalogs = LexiconCatalog()
        let inventory = DictionaryBrowser.Inventory(revisions: [], hidden: [])
        await catalogs.appear(inventory) { throw CocoaError(.fileReadUnknown) }
        #expect(catalogs.loaded?.inventory == inventory)
        #expect(catalogs.loaded?.catalog == nil)
        await catalogs.appear(inventory) { DictionaryCatalog([], hidden: []) }
        #expect(catalogs.loaded?.catalog != nil)
    }

    @Test func catalogFailureLeavesThePinUnloaded() {
        let revision = DictionaryBrowseKey(moduleID: first.id.moduleID, revision: nil)
        let request = StudyPinnedItemView.Request(id: first.id, inventory: .init(revisions: [], hidden: []))
        let changed = StudyPinnedItemView.Request(id: first.id, inventory: .init(revisions: [revision], hidden: []))
        let failure = StudyPinnedItemView.Load.missing(request, catalog: nil)
        #expect(failure == .unavailable(request))
        #expect(changed != request)
        let empty = DictionaryCatalog([], hidden: [])
        #expect(StudyPinnedItemView.Load.missing(changed, catalog: empty) == .loaded(changed))
    }

    @Test func chatNamesTheCoveredToolEvenWithAPin() {
        var study = LampStudyPane().applying(.pin(first)).pane
        for (tool, expected) in [(LampStudyPane.Tool.commentary, "Back to Commentary"),
                                 (.verse, "Back to Verse"), (.notes, "Back to Notes"), (.lexicon, "Back to Lexicon")] {
            study = study.applying(.showTool(tool)).pane.applying(.openChat).pane
            #expect(study.showing.chatBackLabel == expected)
        }
    }

    @Test func chatNamesTheCurrentPin() {
        let study = LampStudyPane().applying(.pin(second)).pane.applying(.pin(first)).pane
        #expect(study.applying(.openChat).pane.showing.chatBackLabel == "Back to Bethany")
    }

    @Test func chatToggleGivesBackTheSamePane() {
        let temporary = TemporaryDefaults("lamp.chat.toggle.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.toggleChat(aiEnabled: false)
        #expect(pane.column == nil)
        pane.toggleChat(aiEnabled: true)
        #expect(pane.column == .chat)
        pane.toggleChat(aiEnabled: true)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.commentary))

        pane.pinBesideReader(first)
        pane.pinBesideReader(second)
        let before = pane.study
        pane.toggleChat(aiEnabled: true)
        #expect(pane.column == .chat)
        pane.toggleChat(aiEnabled: true)
        #expect(pane.column == .study)
        #expect(pane.study == before)
        pane.column = nil
        #expect(!pane.isOpen)
    }

    @Test func savedChatOverAToolReopensOnThatToolWithAIOff() {
        let temporary = TemporaryDefaults("lamp.chat.restore.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let saved = ReaderTabSidebar(pane: .chat, studyTool: "dictionary")
        pane.adopt(saved, defaultTool: "notes", aiEnabled: false)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.lexicon))
        pane.adopt(saved, defaultTool: "notes", aiEnabled: true)
        #expect(pane.column == .chat)
        pane.closeChat()
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.lexicon))
    }

    @Test func adoptingChatWithAIOffRevealsThePin() {
        let temporary = TemporaryDefaults("lamp.pin.chat.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        pane.pinBesideReader(first)
        pane.column = .chat
        var sidebar = ReaderTabSidebar()
        sidebar.setStudyPane(pane.study, isOpen: true)
        pane.adopt(sidebar, defaultTool: "verse", aiEnabled: false)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .pinned(first))
    }

    @Test func aSecondChatTabOpensItsOwnConversation() throws {
        let temporary = TemporaryDefaults("lamp.chat.duplicate.")
        defer { temporary.remove() }
        var tabs = ReaderTabCollection(initialLocation: location)
        let original = UUID()
        tabs.updateSelected(chatID: original)
        tabs.updateSelected(sidebar: ReaderTabSidebar(pane: .chat, studyTool: "notes"))
        let originalID = tabs.selectedID
        _ = tabs.duplicate(originalID)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.adoptTabSidebar(try #require(tabs.selectedTab).sidebar, adoptingPane: true, defaultTool: "verse", aiEnabled: true)
        #expect(pane.column == .chat)
        #expect(!pane.showsChat(chatID: tabs.selectedTab?.chatID, fallback: .chat))
        let started = UUID()
        pane.ensureSelectedTabHasChat(in: &tabs, aiEnabled: true) { started }
        #expect(tabs.selectedTab?.chatID == started)
        #expect(pane.showsChat(chatID: tabs.selectedTab?.chatID, fallback: .study))
        pane.ensureSelectedTabHasChat(in: &tabs, aiEnabled: true) { UUID() }
        #expect(tabs.chatIDs == [original, started])

        // A Chat-to-Chat switch sends no sidebar change. Check the
        // window calls this on selection even when that observer is idle.
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/LibraryRootView.swift")
        let root = try String(contentsOf: source, encoding: .utf8)
        let show = try #require(root.components(separatedBy: "private func showReaderTab(").dropFirst().first)
            .components(separatedBy: "private func ")[0]
        #expect(show.contains("ensureSelectedTabHasChat()"))
    }

    @Test func turningAIOffUncoversTheLivePaneAndTheKeptTabWhenChosen() {
        let temporary = TemporaryDefaults("lamp.chat.disable.")
        defer { temporary.remove() }
        let live = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let kept = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        live.pinBesideReader(first)
        kept.pinBesideReader(second)
        live.column = .chat
        kept.column = .chat
        kept.isOnScreen = false
        live.applyAISetting(enabled: false)
        #expect(live.column == .study)
        #expect(live.study.showing == .pinned(first))
        #expect(kept.column == .chat)
        kept.isOnScreen = true
        kept.adoptTabSidebar(ReaderTabSidebar(), adoptingPane: false, defaultTool: "verse", aiEnabled: false)
        #expect(kept.column == .study)
        #expect(kept.study.showing == .pinned(second))
    }

    private struct DraftField: NSViewRepresentable {
        func makeNSView(context: Context) -> NSTextView { NSTextView() }
        func updateNSView(_ view: NSTextView, context: Context) {}
    }

    @Test func chatKeepsItsDraftFieldAcrossBackAndReopen() throws {
        let temporary = TemporaryDefaults("lamp.chat.draft.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let id = UUID()
        func content() -> AnyView {
            AnyView(ReaderSidebarContent(showsChat: pane.showsChat(chatID: id, fallback: .study)) {
                Text("Study")
            } chat: {
                DraftField()
            })
        }
        func field(in view: NSView) -> NSTextView? {
            if let field = view as? NSTextView { return field }
            for child in view.subviews {
                if let field = field(in: child) { return field }
            }
            return nil
        }
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 410, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        pane.column = .study
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(field(in: host) == nil)
        pane.toggleChat(aiEnabled: true)
        host.rootView = content()
        host.layoutSubtreeIfNeeded()
        let draft = try #require(field(in: host))
        draft.string = "What does this mean?"
        try #require(window.makeFirstResponder(draft))
        pane.closeChat()
        host.rootView = content()
        host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder !== draft)
        #expect(field(in: host) === draft)
        pane.toggleChat(aiEnabled: true)
        host.rootView = content()
        host.layoutSubtreeIfNeeded()
        #expect(field(in: host) === draft)
        #expect(field(in: host)?.string == "What does this mean?")
    }

    @Test func unchangedPaneKeepsThePendingLink() {
        let temporary = TemporaryDefaults("lamp.pin.link.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        pane.pinBesideReader(first)
        let link = pane.beginLink()
        pane.apply(.showPinned)
        #expect(pane.isLinkWanted(link))
        pane.apply(.follow(second))
        #expect(!pane.isLinkWanted(link))
    }

    @Test func twoTabsKeepTheirPinsAcrossSwitchAndRelaunch() throws {
        let temporary = TemporaryDefaults("lamp.pin.tabs.")
        defer { temporary.remove() }
        let session = UUID()
        var tabs = ReaderTabCollection(initialLocation: location)
        let a = tabs.selectedID
        let pane = StudyPaneState(defaults: temporary.defaults)
        pane.pinBesideReader(first)
        pane.apply(.follow(second))
        pane.record(in: &tabs)

        let b = tabs.add(location: location)
        pane.adopt(try #require(tabs.selectedTab).sidebar, defaultTool: "notes")
        #expect(pane.study.pinned == nil)
        pane.pinBesideReader(first)
        pane.tool = "verse"
        pane.record(in: &tabs)
        tabs.select(a)
        pane.adopt(try #require(tabs.selectedTab).sidebar, defaultTool: "notes")
        #expect(pane.study.showing == .pinned(second))
        #expect(pane.study.backSteps == [first])

        ReaderTabSessionStore.save(tabs, session: session, defaults: temporary.defaults)
        var restored = ReaderTabSessionStore.load(
            session: session, resumingLastSession: true, defaults: temporary.defaults,
            translationIDs: ["bible"], fallbackLocation: nil
        )
        let fresh = StudyPaneState(defaults: temporary.defaults)
        #expect(restored.selectedID == a)
        fresh.adopt(try #require(restored.selectedTab).sidebar, defaultTool: "notes")
        #expect(fresh.column == .study)
        #expect(fresh.study.showing == .pinned(second))
        fresh.apply(.back)
        #expect(fresh.study.showing == .pinned(first))
        restored.select(b)
        fresh.adopt(try #require(restored.selectedTab).sidebar, defaultTool: "notes")
        #expect(fresh.study.showing == .tool(.verse))
        #expect(fresh.study.pinned == first)
        #expect(fresh.study.backSteps.isEmpty)
    }

    enum Write: CaseIterable {
        case pin, tool, lookup, typedQuery, analysis, chat, closeChat, closeStudy, newTab, newLocation, duplicate, switchTab
    }

    @Test(arguments: Write.allCases)
    func eachSidebarWriteKeepsThePinAndBack(_ write: Write) throws {
        let temporary = TemporaryDefaults("lamp.pin.write.")
        defer { temporary.remove() }
        var tabs = ReaderTabCollection(initialLocation: location)
        let original = tabs.selectedID
        let pane = StudyPaneState(defaults: temporary.defaults)
        pane.pinBesideReader(first)
        pane.pinBesideReader(second)
        switch write {
        case .tool: pane.apply(.showTool(.commentary))
        case .lookup: pane.lookUp(DictionaryLookup(keys: ["G26"], word: "love"))
        case .typedQuery: pane.dictionaryQuery = "love"
        case .analysis: pane.analysisKeys = ["H1"]
        case .chat: pane.column = .chat
        case .closeChat:
            pane.column = .chat
            pane.column = nil
        case .closeStudy: pane.column = nil
        case .pin, .newTab, .newLocation, .duplicate, .switchTab: break
        }
        pane.record(in: &tabs)
        switch write {
        case .newTab: tabs.addBlank()
        case .newLocation: tabs.add(location: location)
        case .duplicate:
            _ = tabs.duplicate(original)
            #expect(tabs.selectedTab?.sidebar.studyPane().pinned == second)
        case .switchTab:
            tabs.addBlank()
            tabs.select(original)
        default: break
        }
        let saved = try #require(tabs.tabs.first { $0.id == original }).sidebar
        let study = saved.studyPane()
        #expect(study.pinned == second)
        #expect(study.backSteps == [first])
        #expect(study == pane.study)
        #expect(saved.pane == pane.column)
        #expect(saved.dictionaryQuery == pane.dictionaryQuery)
        #expect(saved.dictionaryKeys == (pane.dictionaryLookup?.keys ?? []))
        #expect(saved.dictionaryWord == pane.dictionaryLookup?.word)
        #expect(saved.analysisKeys == pane.analysisKeys)
        let restored = StudyPaneState(defaults: temporary.defaults)
        restored.adopt(saved, defaultTool: "verse")
        #expect(restored.study == pane.study)
        #expect(restored.column == pane.column)
        switch write {
        case .lookup: #expect(study.showing == .tool(.lexicon))
        case .tool: #expect(study.showing == .tool(.commentary))
        case .chat: #expect(study.isChatOpen && saved.pane == .chat)
        case .closeChat, .closeStudy: #expect(saved.pane == nil && !study.isChatOpen)
        default: #expect(study.showing == .pinned(second))
        }
    }

    @Test func pinBesideReaderNamesOnlyTheDisplacedEntry() {
        let temporary = TemporaryDefaults("lamp.pin.replace.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        #expect(pane.replacementLine(for: first) == nil)
        pane.showCommentary(CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 43, sectionID: "intro"))
        #expect(pane.isAway(installedCommentaryIDs: ["NIC"]))
        pane.pinBesideReader(first)
        #expect(!pane.isAway(installedCommentaryIDs: ["NIC"]))
        pane.column = .chat
        #expect(pane.replacementLine(for: first) == nil)
        #expect(pane.replacementLine(for: second) == "Replaces Bethany, which stays in Recent Pins.")
        #expect(pane.study.pinned == first)
        #expect(pane.recentPins.entries == [first])
        pane.pinBesideReader(second)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .pinned(second))
        #expect(pane.recentPins.entries == [second, first])
    }

    @Test func recentIsSharedAcrossTabsAndUnpinKeepsTheEntry() {
        let temporary = TemporaryDefaults("lamp.pin.shared.")
        defer { temporary.remove() }
        let a = StudyPaneState(defaults: temporary.defaults)
        let b = StudyPaneState(defaults: temporary.defaults)
        a.pinBesideReader(first)
        b.pinBesideReader(second)
        #expect(a.recentPins.entries == [second, first])
        b.apply(.chooseRecent(first.id, from: b.recentPins.entries))
        #expect(b.study.showing == .pinned(first))
        #expect(b.study.backSteps == [second])
        b.apply(.unpin)
        #expect(b.study.pinned == nil)
        #expect(a.study.pinned == first)
        #expect(a.recentPins.entries == [first, second])
    }

    @Test(arguments: [true, false])
    func closingATabRecordsItsOwnPin(selected: Bool) {
        let temporary = TemporaryDefaults("lamp.pin.close.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        var tabs = ReaderTabCollection(initialLocation: location)
        let a = tabs.selectedID
        pane.pinBesideReader(first)
        pane.record(in: &tabs)
        let b = tabs.add(location: location)
        pane.adopt(ReaderTabSidebar(), defaultTool: "verse")
        pane.pinBesideReader(second)
        // Exercise a close before the window's change observer has saved B.
        pane.recentPins.record(selected ? [first] : [second])
        _ = pane.closeTab(selected ? b : a, in: &tabs)
        #expect(pane.recentPins.entries.first == (selected ? second : first))
        #expect(tabs.selectedID == (selected ? a : b))
    }

    @Test func toolLinesNameWhatEachToolFollows() {
        for tool in LampStudyPane.Tool.allCases {
            #expect(tool.followIcon == (tool == .lexicon ? "hand.tap" : "book"))
        }
        #expect(LampStudyPane.Tool.commentary.followLine == "Follows the verse")
        #expect(LampStudyPane.Tool.verse.followLine == "Follows the verse")
        #expect(LampStudyPane.Tool.notes.followLine == "Follows the verse")
        #expect(LampStudyPane.Tool.lexicon.followLine == "Follows a tapped word")
    }

    @Test func dictionaryClickRouting() throws {
        for kind in [LampDictionarySource.Kind.dictionary, .lexicon] {
            #expect(StudyEntryRoute.decide(insidePin: false, command: false, kind: kind) == .peek)
            #expect(StudyEntryRoute.decide(insidePin: false, command: true, kind: kind) == .pin)
        }
        for command in [false, true] {
            #expect(StudyEntryRoute.decide(insidePin: true, command: command, kind: .dictionary) == .follow)
            #expect(StudyEntryRoute.decide(insidePin: true, command: command, kind: .lexicon) == .lexicon)
        }
        let url = try #require(URL(string: "lampbible://dictionary?module=djg&entry=bethany"))
        #expect(DictionaryArticlePlace(url: url) == DictionaryArticlePlace(moduleID: "djg", key: "bethany"))
    }

    @Test func savedDictionaryToolOpensLexicon() {
        let temporary = TemporaryDefaults("lamp.pin.tool.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults)
        pane.adopt(ReaderTabSidebar(pane: .study, studyTool: "dictionary"), defaultTool: "verse")
        #expect(pane.study.showing == .tool(.lexicon))
        #expect(pane.tool == "dictionary")
        #expect(StudyToolPicker.tools.first { $0.id == .lexicon }?.title == "Lexicon")
        pane.pinBesideReader(first)
        pane.tool = "dictionary"
        #expect(pane.study.showing == .tool(.lexicon))
        #expect(pane.study.pinned == first)
    }
}
