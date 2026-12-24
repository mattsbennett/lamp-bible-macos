import AppKit
import Combine
import LampBibleMacSupport
import LampCore
import SwiftUI
import Testing
import WebKit
@testable import LampBibleMac

/// What the Study menu asks of a pane.
@MainActor
struct StudyMenuTests {
    private let judea = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "judea", title: "Villages of Judea")
    private let bethany = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "bethany", title: "Bethany")

    private func withPane(_ body: (StudyPaneState) throws -> Void) rethrows {
        let temporary = TemporaryDefaults("lamp.menu.study.")
        defer { temporary.remove() }
        try body(StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults))
    }

    @Test func aToolOrThePinOpensTheColumnOnItself() {
        withPane { pane in
            pane.pinBesideReader(bethany)
            for column in [nil, ReaderSidebar.chat, .study] {
                for tool in LampStudyPane.Tool.allCases {
                    pane.column = column
                    pane.follow(.tool(tool))
                    #expect(pane.column == .study && pane.study.showing == .tool(tool))
                }
                pane.column = column
                pane.follow(.pinned)
                #expect(pane.column == .study && pane.study.showing == .pinned(bethany))
            }
        }
    }

    /// Core goes back only from a pin on show.
    @Test(arguments: [ReaderSidebar.study, .chat])
    func backFromAToolOrChatLandsOnThePinBefore(_ column: ReaderSidebar) {
        withPane { pane in
            pane.pinBesideReader(judea)
            pane.pinBesideReader(bethany)
            pane.apply(.showTool(.commentary))
            pane.column = column
            pane.follow(.previousPin)
            #expect(pane.column == .study && pane.study.showing == .pinned(judea))
            #expect(pane.study.backSteps.isEmpty)
            #expect(pane.recentPins.entries == [judea, bethany])
        }
    }

    /// Its row can be a moment behind.
    @Test(arguments: [nil, ReaderSidebar.chat, .study])
    func aPinOrAStepBackThatHasGoneChangesNothing(_ column: ReaderSidebar?) {
        withPane { pane in
            @MainActor func check(_ requests: [StudyRequest]) {
                for tool in [LampStudyPane.Tool.lexicon, .verse] {
                    pane.apply(.showTool(tool))
                    pane.column = column
                    let study = pane.study
                    for request in requests {
                        #expect(!pane.follow(request))
                        #expect(pane.study == study && pane.column == column, "\(request)")
                    }
                }
            }
            check([.pinned, .previousPin])
            // The first pin has none before it.
            pane.pinBesideReader(bethany)
            check([.previousPin])
            #expect(pane.follow(.pinned) && pane.follow(.tool(.verse)))
            pane.pinBesideReader(judea)
            #expect(pane.follow(.previousPin) && pane.study.showing == .pinned(bethany))
        }
    }

    @Test func unpinningUnderChatLeavesChatOpen() {
        withPane { pane in
            pane.pinBesideReader(bethany)
            pane.column = .chat
            pane.unpin()
            #expect(pane.study.pinned == nil && pane.column == .chat)
            #expect(pane.recentPins.entries == [bethany])
            pane.pinBesideReader(bethany)
            pane.unpin()
            #expect(pane.study.pinned == nil && pane.column == .study)
        }
    }

    /// View's two rows: each shows its half of the column over the other, and
    /// hides it. The chat gives way to the tools, whose column it is.
    @Test func theColumnIsShownAndHidden() {
        withPane { pane in
            for (column, afterTools, afterChat) in [
                (nil, .study, .chat), (.study, nil, .chat), (.chat, .study, .study),
            ] as [(ReaderSidebar?, ReaderSidebar?, ReaderSidebar?)] {
                pane.column = column
                pane.toggleTools()
                #expect(pane.column == afterTools, "\(String(describing: column))")
                pane.column = column
                pane.toggleChat(aiEnabled: true)
                #expect(pane.column == afterChat, "\(String(describing: column))")
            }
        }
    }

    /// `LibraryRootView` is too much to host, so its source is read.
    @Test func theLibraryWindowFollowsEachRequest() throws {
        let root = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/LibraryRootView.swift"), encoding: .utf8)
        func between(_ start: String, _ end: String) throws -> String {
            let start = try #require(root.range(of: start)).upperBound
            return root[start...].components(separatedBy: end)[0]
        }
        let follow = try between("private func follow(_ request: StudyRequest) {", "\n    }\n")
        #expect(follow.contains("openArticle(article) { select(.dictionaries) }"))
        #expect(follow.contains("go(to: .book(moduleID: pin.moduleID, sectionID: pin.key))"))
        #expect(follow.contains("go(to: pin.writingRoute(in: model.devotionals) ?? .section(.devotionals))"))
        #expect(follow.contains("studyPane.composeNote(on: verse, in: workspace, model: model)\n            select(.reader)"))
        #expect(follow.contains("case .note:\n            guard let verse = workspace.verseForNote else { return }"))
        #expect(follow.contains("if studyPane.follow(request) { select(.reader) }"))
        #expect(follow.contains("case .pin(let item): pinBesideReader(item)"))
        #expect(follow.contains("if isReaderSelection(selection) { studyPane.toggleTools() }"))
        #expect(follow.contains("if isReaderSelection(selection) { studyPane.toggleChat(aiEnabled: aiFeaturesEnabled) }"))
        // The toolbar's buttons do the same, and say the menu's key.
        let toolbar = try between("private var readerToolbar: some ToolbarContent {", "\n    }\n")
        #expect(toolbar.contains("LampMenuBar.studyColumn(menuContext)"))
        #expect(toolbar.contains("if column.count > 1 {\n                Button {\n                    studyPane.toggleChat(aiEnabled: aiFeaturesEnabled)"))
        #expect(toolbar.contains("chatBackLabel : column[1].tooltip)"))
        #expect(toolbar.contains("studyPane.toggleTools()") && toolbar.contains(".help(column[0].tooltip)"))
        #expect(toolbar.contains("selection: layoutChoice.selection"))
        // A tool asked for as the window opens waits for its tabs, whose pane it would be lost with.
        let route = try between("case .study(let request):", "\n        case ")
        #expect(route.contains("hasRestoredReaderTabs else { pendingRoute = route; return }"))
        #expect(root.contains("if ready, let pendingRoute { go(to: pendingRoute) }"))
        // The palette goes the same way.
        #expect(try between("private func paletteCommands()", "\n    }\n").contains("go(to: .study(.tool(tool)))"))
        #expect(root.contains(".modifier(SaysStudy(verse: workspace.verseForNote, pane: studyPane, model: model))"))
        #expect(root.contains("scrollLink: scrollLink,\n            paletteScope: $paletteScope"))
    }

    /// Each place that has a pin button offers the menus the same item.
    @Test func everyPlaceWithAPinButtonOffersItsItem() throws {
        let library = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library")
        for (file, offered) in [
            ("DictionariesView.swift", ["OffersPin(item: pin == nil ? nil : shown, shown: shown?.id)"]),
            ("BookModulesView.swift", ["OffersPin(item: section.bookPin)"]),
            // A writing is still the one shown on a document that can't be pinned.
            ("DevotionalsAndQuizzesView.swift", [
                "OffersPin(item: shownFileName == nil ? devotional.writingPin : nil, shown: devotional.writingPin.id)",
                "WritingEditorChrome.OffersWriting(chrome: editorChrome, covered: covered || !toolbar)",
            ]),
            ("DevotionalEditorView.swift", [
                "OffersPin(item: covered ? nil : chrome.pin, shown: covered ? nil : chrome.writing)", "WritingEditorChrome.OffersWriting(chrome: chrome, done: done.action)",
            ]),
        ] {
            let source = try String(contentsOf: library.appendingPathComponent(file), encoding: .utf8)
            for each in offered { #expect(source.contains(".modifier(\(each))"), "\(file): \(each)") }
            guard file == "DevotionalEditorView.swift" else { continue }
            #expect(source.contains("pin: isEditingPrimaryDocument ? writing : nil,\n            writing: writing?.id,"))
        }
        // The buttons send the menu's command, to the window they are in.
        let button = try String(contentsOf: library.appendingPathComponent("StudyPinnedItemView.swift"), encoding: .utf8)
        #expect(button.contains("registry.send(.route(.study(.pin(item))), in: host?.window)"))
    }
}

extension NotesInspectorTests {
    /// Whether the note's page has the keyboard and its caret.
    private func isWriting(on verse: Int, _ shown: Shown) -> Bool {
        guard let web = page(in: shown.host)?.webView, shown.pane.noteToWrite == nil else { return false }
        return shown.host.window?.firstResponder === web && shown.pane.noteDraft(on: verse, in: mine)?.isOnAPage == true
    }

    /// Edit Note, and Add Note where there is none, from any tool and from
    /// Read. Again with the note open, the caret goes back to it.
    @Test func aNoteAskedForOpensWithTheCaretInIt() async throws {
        // The first editor's page is ready before its note is read, which
        // waits for this.
        let read = DispatchSemaphore(value: 0)
        defer { read.signal() }
        // A page off the screen draws no frame, at which its editor takes the caret.
        let drawNow = "window.requestAnimationFrame = draw => { draw(0); return 0 }; true"
        try await withPane(beforeShowing: { library in
            let page = TipTapEditorPool.shared.page(libraryRootURL: library.rootURL, compact: true)
            try await wait(NSView()) { page.isReady && page.canLoad }
            #expect(await pages.evaluate(page.webView, drawNow) as? Bool == true)
            TipTapEditorPool.shared.giveBack(page)
        }) { shown in
            let window = try #require(shown.host.window)
            for verse in [seven, eight] {
                shown.pane.apply(.showTool(.commentary))
                shown.pane.column = nil
                shown.defaults.set(true, forKey: "notes.readingMode")
                shown.reader.focusVerse(verse)
                if verse == seven { holdNow(shown.model.library, until: read) }
                shown.pane.composeNote(on: verse, in: shown.reader, model: shown.model)
                #expect(shown.pane.column == .study && shown.pane.study.showing == .tool(.notes))
                // The column has to open, and wraps the page again.
                #expect(shown.reader.verseToKeepInView == verse)
                if verse == seven {
                    // Until it is read the page takes no typing, so no caret.
                    try await wait(shown.host) { shown.pane.noteDraft(on: verse, in: mine)?.isOnAPage == true }
                    for _ in 0..<5 {
                        await turn()
                        shown.host.layoutSubtreeIfNeeded()
                    }
                    #expect(shown.pane.noteDraft(on: verse, in: mine)?.hasLoaded == false)
                    #expect(shown.pane.noteToWrite == NoteDraftKey(verse, mine), "taken for given before the note was read")
                    read.signal()
                }
                try await wait(shown.host) { isWriting(on: verse, shown) }
                #expect(!shown.defaults.bool(forKey: "notes.readingMode"))
                let web = try #require(page(in: shown.host)?.webView)
                if verse == seven {
                    let isInEditor = await pages.evaluate(web, "document.activeElement.classList.contains('ProseMirror')") as? Bool
                    #expect(isInEditor == true, "opened with the caret nowhere")
                }

                // The editor takes its caret at the page's next frame, and a
                // page off the screen draws none.
                _ = await pages.evaluate(web, """
                    window.frames = window.requestAnimationFrame; document.activeElement.blur();
                    window.requestAnimationFrame = draw => { draw(0); return 0 }; true
                    """)
                try #require(window.makeFirstResponder(nil))
                shown.pane.composeNote(on: verse, in: shown.reader, model: shown.model)
                #expect(shown.reader.verseToKeepInView == nil)
                try await wait(shown.host) { isWriting(on: verse, shown) }
                let inNote = await pages.evaluate(web, "document.activeElement.classList.contains('ProseMirror')") as? Bool
                #expect(inNote == true)
                _ = await pages.evaluate(web, "window.requestAnimationFrame = window.frames; true")
            }
            // Nothing was typed, so nothing is kept to save.
            #expect(shown.pane.unsavedNotes.isEmpty)
        }
    }
}

/// The Study menu's keys from inside a note's editor. In the suite of the
/// editor's own pages, which is serialized, so no two run side by side.
extension TipTapReviewMarksPageTests {
    /// As AppKit gives a key out: the window that has the keys is asked, and
    /// then the menu. A web page keeps the key until it has looked at it, and
    /// has AppKit give it out again if it has no use for it.
    @Test func aStudyKeyReachesTheMenuWhileANoteIsTyped() async throws {
        guard #available(macOS 15, *) else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = TipTapEditorPool().page(libraryRootURL: root, compact: true)
        defer { page.tearDown() }
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        coordinator.setContent(text)
        coordinator.attach(page)
        try await waitUntil("the note is on the page") { coordinator.hasLoadedContent }
        let web = page.webView
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        web.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        web.isHidden = false
        window.contentView = web
        window.showOffScreen()
        coordinator.takeCaret()
        #expect(window.firstResponder === web)
        _ = await evaluate(web, """
            window.seen = 0; document.addEventListener('keydown', e => { if (e.metaKey) window.seen += 1 }, true); true
            """)

        let notifications = NotificationCenter()
        let registry = CommandPaletteWindows.Registry(
            keyWindow: { window }, windows: { [window] }, notifications: notifications, beep: {})
        let host = CommandPaletteWindows.Host(kind: .library)
        host.place = .reader
        registry.register(host, in: window)
        var chosen: [PendingLibraryCommands.Command] = []
        let watch = notifications.publisher(for: .lampLibraryCommand).sink {
            if let command = $0.userInfo?["command"] as? PendingLibraryCommands.Command { chosen.append(command) }
        }
        defer { watch.cancel() }

        let app = NSApplication.shared, bar = NSMenu(), before = app.mainMenu
        let study = NSMenuItem(title: "Study", action: nil, keyEquivalent: "")
        study.submenu = NSHostingMenu(rootView: StudyTools(windows: registry))
        let settings = TemporaryDefaults("lamp.menu.studyKeys.")
        defer { settings.remove() }
        settings.defaults.set(true, forKey: AIFeatures.key)
        let view = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        view.submenu = NSHostingMenu(rootView: StudyColumnRows(windows: registry).defaultAppStorage(settings.defaults))
        bar.addItem(view)
        bar.addItem(study)
        app.mainMenu = bar
        defer { app.mainMenu = before }
        for menu in [view, study] { menu.submenu?.update() }
        func press(_ key: String, _ code: UInt16, with shift: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift.union(.command), timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code
            ))
        }

        #expect(window.performKeyEquivalent(with: try press("3", 20)))
        try await waitUntil("the row is chosen") { !chosen.isEmpty }
        await pageHasAnswered(web)
        #expect(chosen == [.route(.study(.tool(.notes)))])
        #expect(await evaluate(web, "window.seen") as? Int == 1)
        #expect(await evaluate(web, "window.editorAPI.getContent()") as? String == text)

        // Italic is ⌘I in the note, and the column's key has Shift.
        for (key, code, asked) in [("I", 34, StudyRequest.toggleTools), ("J", 38, .toggleChat)] as [(String, UInt16, StudyRequest)] {
            let before = chosen.count
            #expect(window.performKeyEquivalent(with: try press(key, code, with: .shift)))
            try await waitUntil("\(key) is chosen") { chosen.count > before }
            await pageHasAnswered(web)
            #expect(chosen.last == .route(.study(asked)) && chosen.count == before + 1)
        }
        #expect(await evaluate(web, "window.editorAPI.getContent()") as? String == text)
        chosen.removeLast(2)

        // In plain Markdown a text view has the keys, and leaves this one.
        let plain = MeasuredTextView(usingTextLayoutManager: false)
        window.contentView = plain
        try #require(window.makeFirstResponder(plain))
        let verse = try press("2", 19)
        #expect(!window.performKeyEquivalent(with: verse) && bar.performKeyEquivalent(with: verse))
        #expect(chosen.last == .route(.study(.tool(.verse))) && chosen.count == 2)
        let column = try #require(LampMeasure.commandKey(34, .maskShift))
        #expect(!window.performKeyEquivalent(with: column) && bar.performKeyEquivalent(with: column))
        #expect(chosen.last == .route(.study(.toggleTools)))
    }
}
