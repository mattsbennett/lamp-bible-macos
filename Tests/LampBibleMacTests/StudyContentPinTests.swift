import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Observation
import SwiftUI
import Testing
import WebKit
@testable import LampBibleMac

@MainActor
struct StudyContentPinTests {
    static let writing = LampDevotional(
        id: "sunday", moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
        title: "Why Jesus Waited", content: "When Jesus heard that Lazarus was ill, he stayed **two days** longer.",
        isEditable: true
    )

    static func installAtlas(at root: URL) async throws -> LampLibrary {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let archive = try LampModuleCompiler().compile(
            data: Data(#"""
            {
              "meta": {"schemaVersion":"1.0","id":"atlas","type":"book","title":"A Bible Atlas","language":"en"},
              "sections": [
                {"id":"villages","type":"chapter","title":"Villages of Judea","content":[
                  {"type":"paragraph","content":{"text":"Bethany lay on the eastern slope of the Mount of Olives.",
                    "annotations":[{"type":"link","start":0,"end":7,"data":{"target":{"section":"bethany","anchor":"road"}}}]}}
                ]},
                {"id":"bethany","type":"chapter","title":"Bethany","content":[
                  {"type":"paragraph","content":{"text":"The village was home to Mary, Martha and Lazarus."}},
                  {"id":"road","type":"paragraph","content":{"text":"The road from Jerusalem led over the ridge."}}
                ]}
              ]
            }
            """#.utf8), sourceFilename: "atlas.json", destinationURL: root.appendingPathComponent("atlas.lamp")
        )
        _ = try await library.install(from: archive.outputURL)
        return library
    }

    private let villages = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "villages", title: "Villages of Judea")
    private let bethany = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "bethany", title: "Bethany")

    @Test func bookAndWritingReopenInTheirOwnTabs() throws {
        let temporary = TemporaryDefaults("lamp.pin.tabs.")
        defer { temporary.remove() }
        let location = ReaderLocation(translationID: "bible", bookNumber: 43, chapterNumber: 11)
        let session = UUID()
        var tabs = ReaderTabCollection(initialLocation: location)
        let a = tabs.selectedID
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.pinBesideReader(villages)
        #expect(pane.study.pinPassage == villages.bookPassage)
        pane.record(in: &tabs)
        let b = tabs.add(location: location)
        pane.adopt(try #require(tabs.selectedTab).sidebar, defaultTool: "verse")
        pane.scrollMemory.track(tab: b)
        pane.pinBesideReader(Self.writing.writingPin)
        let passage = Self.writing.writingPin.writingPassage
        let scroll = try #require(pane.scrollMemory.writingPin(passage: passage))
        scroll.save(617)
        pane.record(in: &tabs)
        tabs.select(a)
        pane.adopt(try #require(tabs.selectedTab).sidebar, defaultTool: "verse")
        #expect(pane.study.showing == .pinned(villages))
        ReaderTabSessionStore.save(tabs, session: session, defaults: temporary.defaults)
        var restored = ReaderTabSessionStore.load(
            session: session, resumingLastSession: true, defaults: temporary.defaults,
            translationIDs: ["bible"], fallbackLocation: nil
        )
        let fresh = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        for (tab, expected) in [(a, villages), (b, Self.writing.writingPin)] {
            restored.select(tab)
            fresh.adopt(try #require(restored.selectedTab).sidebar, defaultTool: "notes")
            #expect(fresh.column == .study)
            #expect(fresh.study.showing == .pinned(expected))
            #expect(fresh.study.backSteps.isEmpty)
        }
        #expect(!fresh.scrollMemory.prepare(tab: a))
        #expect(fresh.scrollMemory.prepare(tab: b))
        let reopened = try #require(fresh.scrollMemory.writingPin(passage: passage))
        #expect(reopened.offset == 617)
        fresh.scrollMemory.forget(tab: b)
        reopened.save(900)
        #expect(!fresh.scrollMemory.prepare(tab: b))
    }

    @Test func recentNamesBothKindsAndCanReopenThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await Self.installAtlas(at: root)
        let modules = try await library.installedModules()
        let temporary = TemporaryDefaults("lamp.pin.recent.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let writing = Self.writing.writingPin
        let article = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "a", title: "Bethany")
        pane.pinBesideReader(villages)
        #expect(pane.replacementLine(for: writing) == "Replaces Villages of Judea, which stays in Recent Pins.")
        pane.pinBesideReader(writing)
        pane.pinBesideReader(article)
        let recent = StudyPinControl.otherPins(pane.recentPins.entries, current: pane.study.pinned)
        #expect(recent == [writing, villages])
        #expect(recent.map { StudyPinControl.source($0, modules: modules) } == ["Writing", "A Bible Atlas"])
        for pin in [villages, writing] {
            pane.apply(.chooseRecent(pin.id, from: pane.recentPins.entries))
            #expect(pane.study.showing == .pinned(pin))
        }
        #expect(pane.study.backSteps.first == villages)
    }

    @Test func pinButtonExplainsAndImmediatelyReplacesEitherKind() {
        let temporary = TemporaryDefaults("lamp.pin.replace.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.pinBesideReader(villages)
        var commands = PendingLibraryCommands()
        for (item, previous) in [(Self.writing.writingPin, villages), (villages, Self.writing.writingPin)] {
            let button = PinBesideReaderButton(item: item, pane: pane) { requested in
                commands.requestPin(requested, ready: true, pin: pane.pinBesideReader)
            }
            #expect(button.replacementLine == "Replaces \(previous.title), which stays in Recent Pins.")
            var toolbar = button
            toolbar.inToolbar = true
            #expect(toolbar.buttonHelp == "Pin Beside Reader\nReplaces \(previous.title), which stays in Recent Pins.")
            button.requestPin()
            #expect(pane.study.showing == .pinned(item))
            #expect(button.replacementLine == nil)
            #expect(toolbar.buttonHelp == "Pin Beside Reader")
        }
    }

    @Test func readingAPinNeverClaimsOrEditsTheWriting() throws {
        let id = UUID().uuidString
        let writing = LampDevotional(id: id, moduleID: "mine", moduleName: "My Writing",
                                     title: "Why Jesus Waited", content: "Two days", isEditable: true)
        let editor = UUID(), other = UUID()
        defer {
            OpenWritingEditors.unregister(writingID: id, token: editor)
            OpenWritingEditors.unregister(writingID: id, token: other)
        }
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: editor))
        let pin = writing.writingPin
        #expect(pin == LampPinnedItem(kind: .writing, moduleID: "mine", key: id, title: "Why Jesus Waited"))
        let saved = try #require(pin.writing(in: [writing]))
        let temporary = TemporaryDefaults("lamp.pin.visibility.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.pinBesideReader(pin)
        func readingPage() -> TipTapEditorView {
            saved.readingPage(root: FileManager.default.temporaryDirectory, size: 16,
                              typeface: .readerDefault, text: saved.displayMarkdown, isVisible: pane.showsPinnedWriting)
        }
        final class Changes { var count = 0 }
        let changes = Changes()
        withObservationTracking { _ = readingPage().isVisible } onChange: { changes.count += 1 }
        pane.isOnScreen = false
        #expect(changes.count == 1)
        #expect(!readingPage().isVisible)
        pane.isOnScreen = true
        #expect(readingPage().isVisible)
        pane.toggleChat(aiEnabled: true)
        #expect(readingPage().isVisible)
        pane.closeChat()
        let page = readingPage()
        #expect(page.isVisible)
        #expect(page.viewMode == .read)
        #expect(page.documentKey == nil)
        page.markdownContent = "changed"
        #expect(page.markdownContent == "Two days")
        #expect(!OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: other))
        OpenWritingEditors.unregister(writingID: id, token: editor)
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: id, token: other))
    }

    @Test func installedPinKeepsItsModuleBesideAnEditableTwin() {
        let installed = LampDevotional(id: Self.writing.id, moduleID: "book", moduleName: "Book",
                                       title: "Reading", content: "Installed")
        let route = installed.writingPin.writingRoute(in: [Self.writing, installed])
        #expect(route == .writing(installed.id, module: LampExactID("book")))
    }

    @Test func writingFollowsSavesAndBecomesUnavailableAfterDeletion() async throws {
        let temporary = TemporaryDefaults("lamp.pin.writing.")
        defer { temporary.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let writing = try await model.savePersonalDevotional(Self.writing)
        let pin = writing.writingPin
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        pane.pinBesideReader(pin)
        #expect(pin.writingRoute(in: model.devotionals) == .writing(writing.id, module: LampExactID(writing.moduleID)))
        #expect(pin.writing(in: model.devotionals)?.displayMarkdown == Self.writing.content)
        let updated = LampDevotional(id: writing.id, moduleID: writing.moduleID, moduleName: writing.moduleName,
                                     title: writing.title, content: "New text", isEditable: true)
        try await model.savePersonalDevotional(updated)
        #expect(pin.writing(in: model.devotionals)?.displayMarkdown == "New text")
        try await model.deletePersonalDevotional(id: writing.id)
        #expect(pin.writing(in: model.devotionals) == nil)
        #expect(pin.writingRoute(in: model.devotionals) == nil)
        let other = LampDevotional(id: writing.id, moduleID: "other", moduleName: "Other", title: "Other", content: "")
        #expect(pin.writing(in: [other]) == nil)
        #expect(LampPinnedItem.writing(moduleID: "other", id: "é", title: "").writing(in: [
            LampDevotional(id: "e\u{301}", moduleID: "other", moduleName: "Other", title: "Another", content: "")
        ]) == nil)
        #expect(pane.study.showing == .pinned(pin))
        pane.apply(.unpin)
        #expect(pane.study.pinned == nil)
    }

    @Test func sectionLinksLandInPlaceWithBackAndRespectSupersession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.pin.links.")
        defer { temporary.remove() }
        let library = try await Self.installAtlas(at: root)
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let request = try #require(PinnedBookPage.Request(moduleID: "atlas", sectionID: "villages", model: model))
        let read = try await PinnedBookPage.read(request, library: library)
        let first = try #require(read)
        #expect(first.section.bookPin == villages)
        #expect(first.document.decoded.blocks.count == 1)
        let link = try #require(first.document.index.annotatedTexts.flatMap {
            first.document.attributedText(for: $0).runs.compactMap(\.link)
        }.first)
        pane.pinBesideReader(first.section.bookPin)
        var landed: BookAnchorLanding?
        var fallback = false
        var opened: [LampApplicationLink] = []
        let actions = pane.pinnedLinks(
            model: model, references: ReaderReferenceActions(
                owner: nil, openInCurrent: { _ in }, openInNewTab: { _ in }, openPlace: { opened.append($0) }
            ),
            showBook: { _, landing in landed = landing }, showEntry: { _ in Issue.record("Unexpected article") }
        )
        func click(_ url: URL) {
            _ = BookInlineText.follow(url, footnotes: [], actions: actions, preview: { _ in },
                                      selectFootnote: { _ in }, openWeb: { _ in fallback = true })
        }
        click(link)
        let pending = pane.articleTask
        actions.followed()
        await pending?.value
        #expect(landed == nil)
        #expect(pane.study.showing == .pinned(villages))
        click(link)
        await pane.articleTask?.value
        #expect(landed == BookAnchorLanding(blockIndex: 1))
        #expect(pane.study.showing == .pinned(bethany))
        #expect(pane.study.backSteps == [villages])
        #expect(pane.recentPins.entries == [bethany, villages])
        pane.apply(.back)
        #expect(pane.study.showing == .pinned(villages))
        #expect(!fallback)
        actions.open(.book(moduleID: "atlas", sectionID: "gone", anchor: nil)) { fallback = true }
        await pane.articleTask?.value
        #expect(fallback)
        #expect(pane.study.showing == .pinned(villages))
        #expect(opened.isEmpty)
        for module in ["atlas", "missing"] {
            click(try #require(URL(string: "lampbible://books?module=\(module)&section=gone")))
            await pane.articleTask?.value
            #expect(opened.last == .book(moduleID: module, sectionID: "gone", anchor: nil))
            #expect(pane.study.showing == .pinned(villages))
        }
        click(try #require(URL(string: "lampbible://books?module=atlas&section=bethany")))
        await pane.articleTask?.value
        #expect(pane.study.showing == .pinned(bethany))
        #expect(opened.count == 2)
        try await library.remove(moduleID: "atlas")
        await model.refreshNow()
        #expect(PinnedBookPage.Request(moduleID: "atlas", sectionID: "bethany", model: model) == nil)
        #expect(pane.study.showing == .pinned(bethany))
        pane.apply(.unpin)
        #expect(pane.study.pinned == nil)
    }
}

extension TipTapReviewMarksPageTests {
    private func pages(in view: NSView) -> [TipTapWebView] {
        if let page = view as? TipTapWebView { return [page] }
        return view.subviews.flatMap { pages(in: $0) }
    }

    private func displayedPage(in host: NSView) async throws -> TipTapWebView {
        host.layoutSubtreeIfNeeded()
        let page = try #require(pages(in: host).first)
        let editor = try #require(page.page)
        try await waitUntil("the writing has painted and loaded") {
            host.layoutSubtreeIfNeeded()
            return editor.isUnfitForReuse || editor.owner == nil
                || (editor.owner?.hasLoadedContent == true && !page.isHidden)
        }
        try #require(editor.isReady, "The bundled writing page must load in WebKit")
        try #require(editor.owner?.hasLoadedContent == true)
        try #require(!page.isHidden)
        return page
    }

    private func withScrolledPin(
        _ check: (StudyPaneState, NSHostingView<AnyView>, @MainActor () -> AnyView, TipTapWebView) async throws -> Void
    ) async throws {
        let temporary = TemporaryDefaults("lamp.pin.page.")
        defer { temporary.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        await model.refreshNow()
        let sample = StudyContentPinTests.writing
        let writing = try await model.savePersonalDevotional(LampDevotional(
            id: sample.id, moduleID: sample.moduleID, moduleName: sample.moduleName, title: sample.title,
            content: String(repeating: sample.content + "\n\n", count: 100), isEditable: true
        ))
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let tab = UUID()
        pane.scrollMemory.track(tab: tab)
        pane.pinBesideReader(writing.writingPin)
        func content() -> AnyView {
            AnyView(ReaderSidebarContent(showsChat: pane.column == .chat) {
                StudyPinnedItemView(item: writing.writingPin).environment(pane).environmentObject(model)
            } chat: {
                Text("Chat")
            })
        }
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 410, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        window.contentView = host
        window.showOffScreen()
        defer {
            pane.scrollMemory.forget(tab: tab)
            for page in pages(in: host) { page.page?.markUnfitForReuse() }
            host.rootView = AnyView(EmptyView())
            host.layoutSubtreeIfNeeded()
            window.close()
        }
        let page = try await displayedPage(in: host)
        let offset = await evaluate(page, "window.scrollTo(0, 617); window.scrollY") as? Double
        try #require(offset == 617)
        try await check(pane, host, content, page)
    }

    @Test func chatKeepsThePinnedWritingPageAndItsScroll() async throws {
        try await withScrolledPin { pane, host, content, page in
            let owner = try #require(page.page?.owner)
            pane.toggleChat(aiEnabled: true)
            host.rootView = content()
            host.layoutSubtreeIfNeeded()
            #expect(pages(in: host).first === page)
            #expect(page.page?.owner === owner)
            pane.closeChat()
            host.rootView = content()
            let returned = try await displayedPage(in: host)
            #expect(returned === page)
            #expect(returned.page?.owner === owner)
            #expect(await evaluate(returned, "window.scrollY") as? Double == 617)
        }
    }

    @Test func switchingTabsReleasesThePinnedWritingPageAndRestoresItsScroll() async throws {
        try await withScrolledPin { pane, host, _, page in
            let owner = try #require(page.page?.owner)
            _ = holdingGiveUps {
                pane.isOnScreen = false
                host.isHidden = true
                host.layoutSubtreeIfNeeded()
            }
            #expect(pages(in: host).count == 0)
            #expect(owner.page == nil)
            pane.isOnScreen = true
            host.isHidden = false
            let returned = try await displayedPage(in: host)
            #expect(returned.page?.owner !== owner)
            #expect(await evaluate(returned, "window.scrollY") as? Double == 617)
        }
    }
}
