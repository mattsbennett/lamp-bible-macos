import AppKit
import Foundation
import LampCore
import LampBibleMacSupport
import LampModuleKit
import SwiftUI
import Testing
import WebKit
@testable import LampBibleMac

private extension EnvironmentValues {
    /// Nothing reads this. Changing it has SwiftUI fetch and compare every
    /// value the editor does read, so it learns to compare them sooner.
    @Entry var mountWarmUpPass = 0
}

/// The writing page's review marks across an undo, driven in the bundled page
/// itself: a real WebKit view, the real coordinator, a real ⌘Z.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct TipTapReviewMarksPageTests {
    /// The waits `holdingGiveUps` holds. Another suite's pages can have their own.
    var reads = PageReleaseReads.shared
    let text = "Alpha beta gamma.\n\nDelta epsilon zeta."

    /// A spare whose page scripts never run. Only the pool's capability
    /// check gets an answer, so no web process can race attachment.
    private final class SilentView: WKWebView {
        override func evaluateJavaScript(
            _ script: String, completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil
        ) {
            if script.contains("typeof window.editorAPI.load") { completionHandler?(true, nil) }
        }
    }

    private func sparePage(in pool: TipTapEditorPool, root: URL) -> TipTapEditorPage {
        let view = SilentView()
        let page = TipTapEditorPage(webView: view, key: .init(libraryRootURL: root, compact: false))
        view.navigationDelegate = page
        page.becameReady()
        view.isHidden = false
        pool.giveBack(page)
        #expect(view.isHidden)
        return page
    }

    #if DEBUG || LAMP_MEASURE
    /// An already loaded page, with just the pool check and the read-back
    /// answered here. The coordinator and the editor's readiness run as usual.
    private final class ReadyView: WKWebView {
        var markdown = ""
        var loads = 0
        var replacements = 0
        var reads = 0

        override func evaluateJavaScript(
            _ script: String, completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil
        ) {
            if script.contains("typeof window.editorAPI.load") {
                completionHandler?(true, nil)
            } else if script.contains("editorAPI.getContent()") {
                if script.contains("editorAPI.load(") { loads += 1 }
                else if script.contains("editorAPI.setContent(") { replacements += 1 }
                reads += 1
                completionHandler?(markdown, nil)
            } else {
                completionHandler?(nil, nil)
            }
        }
    }

    /// A ready spare can take the whole writing before SwiftUI has sized it.
    /// Count the line fragments WebKit builds for the same paragraphs at each
    /// width. The first layout must cost no more lines than the full column.
    @Test func aWritingBeforeItsFirstResizeWrapsAtColumnWidth() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = TipTapEditorPool().page(libraryRootURL: root, compact: false)
        defer { page.tearDown() }
        try await waitUntil("the spare can load a writing") { page.canLoad || page.isUnfitForReuse }
        try #require(page.canLoad)
        let view = page.webView
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        coordinator.setContent(LampMeasure.OpenFixture.large.content)
        coordinator.attach(page)
        try await waitUntil("the writing's read-back") { coordinator.hasLoadedContent }

        func lines() async throws -> Int {
            let count = await evaluate(view, """
                (() => {
                  const paragraphs = document.querySelectorAll('.ProseMirror p');
                  if (paragraphs.length !== 500) return null;
                  const range = document.createRange();
                  let lines = 0;
                  for (const p of paragraphs) {
                    range.selectNodeContents(p);
                    lines += range.getClientRects().length;
                  }
                  return lines;
                })()
                """) as? Int
            return try #require(count)
        }
        func resize(to width: Int) async throws {
            view.frame.size = NSSize(width: CGFloat(width), height: 700)
            try await waitUntil("the page has resized to \(width)") {
                await evaluate(view, "window.innerWidth") as? Int == width
            }
        }

        let initial = try await lines()
        try await resize(to: 1000)
        let wide = try await lines()
        try await resize(to: 420)
        let narrow = try await lines()
        #expect(initial == wide)
        #expect(wide >= 500)
        #expect(narrow > wide)
    }

    @Test(arguments: [false, true])
    func theEditorMountsAroundItsPage(inPlace: Bool) async throws {
        try await exerciseMount(inPlace: inPlace, surface: .ready, closeEarly: false)
    }

    @Test(arguments: [false, true])
    func aKeyInMarkdownSurvivesTheMountAndClose(closeEarly: Bool) async throws {
        try await exerciseMount(inPlace: true, surface: .markdown, closeEarly: closeEarly)
    }

    @Test(arguments: [false, true])
    func aKeyInTheBundledPageSurvivesTheMountAndClose(closeEarly: Bool) async throws {
        try await exerciseMount(inPlace: false, surface: .bundled, closeEarly: closeEarly)
    }

    @Test func anAssistantRequestDuringLoadReachesTheWriting() async throws {
        try await exerciseMount(inPlace: false, surface: .assistant, closeEarly: false)
    }

    @Test func aCollectionRenamedBeforeFieldsMountShowsItsNewName() async throws {
        try await exerciseMount(inPlace: false, surface: .rename, closeEarly: false)
    }

    @Test(arguments: [false, true])
    func aFootnoteAskedForBeforeDetailsAppearsImmediately(moveFocus: Bool) async throws {
        try await exerciseMount(inPlace: false, surface: .footnote, closeEarly: false, moveFocus: moveFocus)
    }

    private enum Surface { case ready, markdown, bundled, assistant, rename, footnote }

    private func exerciseMount(inPlace: Bool, surface: Surface, closeEarly: Bool, moveFocus: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.mount.")
        defer { temporary.remove() }
        if surface == .assistant {
            temporary.defaults.set(true, forKey: AIFeatures.key)
            temporary.defaults.set(true, forKey: "devotional.agent.showsSetup")
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let moduleID = surface == .rename ? "sunday-talks" : "personal-devotionals"
        if surface == .rename {
            try await model.createEditableModule(kind: .devotional, name: "Sunday Talks")
        }
        let id = UUID().uuidString
        try await model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: moduleID,
            moduleName: surface == .rename ? "Sunday Talks" : "My Writing",
            title: "Opening", subtitle: "A subtitle", author: "An author", date: "2026-02-01",
            tags: ["one", "two"], category: "Prayer", seriesName: "Winter", seriesOrder: 3,
            keyScriptures: [LampScriptureLink(startReference: 1_001_001)],
            summary: "A summary", content: text, footnotes: "[^1]: A note", isEditable: true
        ))
        await model.refreshNow()
        let original = try #require(try await model.library.devotionals(moduleID: moduleID).first)
        func idle() async throws {
            try Task.checkCancellation()
            await withCheckedContinuation { c in onNextIdle { _ in c.resume() } }
        }

        let pool = TipTapEditorPool.shared
        var page: TipTapEditorPage?
        switch surface {
        case .ready, .assistant, .rename, .footnote:
            let view = ReadyView()
            view.markdown = text
            let spare = TipTapEditorPage(webView: view, key: .init(libraryRootURL: root, compact: false))
            spare.becameReady()
            pool.giveBack(spare)
            page = spare
        case .markdown:
            try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
        case .bundled:
            let spare = pool.page(libraryRootURL: root, compact: false)
            while !spare.canLoad && !spare.isUnfitForReuse { try await idle() }
            try #require(spare.canLoad)
            pool.giveBack(spare)
            page = spare
        }
        let recording = WritingOpenTally.Recording()
        model.writings.summaries.testRecording = recording
        var commits: [WritingEditorMount] = []
        var advance: (@MainActor () -> Void)?
        recording.mountCommitted = { stage, next in
            commits.append(stage)
            advance = next
        }
        defer { recording.mountCommitted = nil; advance = nil }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentViewController = nil; window.close() }
        let chrome = WritingEditorChrome()
        let request = DevotionalEditorRequest(devotionalID: id)
        func editor(pass: Int = 0) -> some View {
            WritingEditor(request: request)
                .environment(\.mountWarmUpPass, pass)
                .environment(\.writingEditorMinimumWidth, inPlace ? nil : 720)
                .environment(chrome).environmentObject(model).defaultAppStorage(temporary.defaults)
        }
        // SwiftUI takes a type's values for changed until it has learnt to
        // compare them, and each such value draws the editor once more. Wait
        // until it compares unchanged editors, and what they read from the
        // environment, such as `openWindow`. One host can stay quiet for
        // hundreds of passes with `openWindow` not learnt, but a new host
        // draws twice until it is, so mount anew until one draws only once.
        // Keep the writing at the gate so no warm-up takes the spare.
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        hold.leave()
        defer { hold.release() }
        var learnt = false
        for _ in 0..<2000 where !learnt {
            recording.tally = WritingOpenTally()
            let warm = NSHostingController(rootView: editor())
            window.contentViewController = warm
            window.showOffScreen()
            while WritingChatTurns.waitingToOpen(id) == 0 { try await idle() }
            try await idle()
            learnt = recording.tally.editorBodies == 1
            var compared = false
            for pass in 1...2000 where !compared {
                try await idle()
                let before = recording.tally.editorBodies
                warm.rootView = editor(pass: pass)
                warm.view.layoutSubtreeIfNeeded()
                compared = before > 0 && recording.tally.editorBodies == before
            }
            try #require(compared)
            window.contentViewController = nil
            while WritingChatTurns.waitingToOpen(id) > 0 { try await idle() }
        }
        try #require(learnt)
        hold.release()
        let pending = surface == .assistant ? WritingChatTurns.hold(id, revision: .distantPast, digest: nil) : nil
        pending?.leave()
        defer { pending?.release() }
        recording.tally = WritingOpenTally()
        let host = NSHostingController(rootView: editor())
        // In place, the library window's size is its own.
        if inPlace { host.sizingOptions = [] }
        window.contentViewController = host
        if inPlace { window.setContentSize(NSSize(width: 1200, height: 740)) }
        window.showOffScreen()
        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
        func bodyText() -> MeasuredTextView? {
            views(host.view).compactMap { $0 as? MeasuredTextView }.first { $0.measure != nil }
        }
        func title() -> NSTextField? {
            views(host.view).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Untitled" }
        }
        if let pending {
            while WritingChatTurns.waitingToOpen(id) == 0 { try await idle() }
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
            pending.release()
        }
        while commits.isEmpty { try await idle() }
        #expect(commits == [.page])
        #expect(recording.mounted.isEmpty)
        #expect(title() == nil)
        let target: NSView
        if let page {
            while page.owner?.hasLoadedContent != true {
                try #require(!page.isUnfitForReuse)
                try await idle()
            }
            page.markUnfitForReuse()
            target = page.webView
            if surface == .bundled {
                page.webView.isHidden = false
                let placed = await evaluate(page.webView, """
                    (() => {
                        const root = document.querySelector('.ProseMirror');
                        root.focus();
                        document.getSelection().collapse(root.querySelector('p').firstChild, 1);
                        return true;
                    })()
                    """) as? Bool
                try #require(placed == true)
            }
        } else {
            while bodyText() == nil { try await idle() }
            let field = try #require(bodyText())
            field.setSelectedRange(NSRange(location: 1, length: 0))
            target = field
        }

        let frame = target.convert(target.bounds, to: nil)
        #expect(frame.height > 300)
        let types = surface == .markdown || surface == .bundled
        let expected = types ? "Ax" + text.dropFirst() : text
        if types {
            try #require(window.makeFirstResponder(target))
            LampMeasure.send(("x", 7), to: window)
            if let page {
                var typed: String?
                for _ in 0..<2000 {
                    try await idle()
                    typed = await evaluate(page.webView, "window.editorAPI.getContent()") as? String
                    if typed != text { break }
                }
                #expect(typed == expected)
            } else {
                #expect(bodyText()?.string == expected)
            }
        }
        if surface == .rename {
            let module = try #require(model.editableModules.first { $0.id == original.moduleID })
            try await model.renameEditableModule(module, name: "Readings")
            #expect(title() == nil)
        }
        if surface == .footnote {
            while page?.owner?.onFootnoteNotInPage == nil { try await idle() }
            try #require(window.makeFirstResponder(target))
            let other = NSTextView(frame: .zero)
            host.view.addSubview(other)
            page?.owner?.onFootnoteNotInPage?("1")
            if moveFocus { try #require(window.makeFirstResponder(other)) }
            try await idle()
            try await idle()
            host.view.layoutSubtreeIfNeeded()
            let note = try #require(views(host.view).compactMap { $0 as? MeasuredTextView }
                .first { $0.string == original.footnotes })
            if moveFocus {
                #expect(window.firstResponder === other)
            } else {
                #expect(window.firstResponder === note)
                #expect(note.selectedRange() == NSRange(location: 6, length: 0))
            }
            #expect(commits == [.page])
        }
        let responder = window.firstResponder
        if !closeEarly {
            let steps: [WritingEditorMount] = [.format, .status, .fields, .metadata, .details]
            for (i, step) in steps.enumerated() {
                let next = try #require(advance)
                advance = nil
                next()
                while advance == nil { try await idle() }
                #expect(commits.last == step)
                if surface != .footnote {
                    let shown = Array(steps.prefix(i + 1))
                    #expect(recording.mounted == shown)
                    #expect((title() != nil) == shown.contains(.fields))
                }
                if surface == .assistant, step == .format || step == .status {
                    #expect(recording.revisionsButtonAppeared == (step == .status))
                }
                if surface == .rename, step == .fields {
                    #expect(recording.mountedModuleName == "Readings")
                }
                if surface == .markdown { #expect(bodyText()?.string == expected) }
                #expect(window.firstResponder === responder)
                #expect(target.window === window)
                #expect(target.convert(target.bounds, to: nil) == frame)
            }
            try await idle()
            if surface != .markdown && surface != .footnote && surface != .rename { #expect(recording.tally.editorBodies <= 2) }
            if surface == .assistant { #expect(WritingChatTurns.isWatched(id)) }
            if let view = page?.webView as? ReadyView {
                #expect(view.loads == 1)
                #expect(view.replacements == 0)
                #expect(view.reads == 1)
            }
        }
        #expect(recording.workspaceMonitors == [id])
        #expect(recording.deckMonitors == [id])
        window.contentViewController = nil
        while WritingChatTurns.isHeld(id) || WritingChatTurns.isWatched(id) { try await idle() }
        let saved = try #require(try await model.library.devotionals(moduleID: moduleID).first)
        #expect(saved.id == id && saved.moduleID == original.moduleID)
        #expect(saved.moduleName == (surface == .rename ? "Readings" : original.moduleName))
        #expect(saved.created == original.created && saved.isEditable == original.isEditable)
        #expect(saved.displayMarkdown == expected)
        #expect(saved.title == original.title && saved.subtitle == original.subtitle && saved.author == original.author)
        #expect(saved.date == original.date && saved.tags == original.tags && saved.category == original.category)
        #expect(saved.seriesName == original.seriesName && saved.seriesOrder == original.seriesOrder)
        #expect(saved.keyScriptures == original.keyScriptures && saved.summary == original.summary)
        #expect(saved.footnotes == original.footnotes && saved.mediaJSON == original.mediaJSON)
    }

    enum OpeningCase: CaseIterable { case markdown, plainText, unavailable, draft }

    @Test(arguments: OpeningCase.allCases)
    func openingAWindowKeepsTheNativeEditorAvailable(_ scenario: OpeningCase) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.window.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let draft = scenario == .draft
        let id = UUID().uuidString
        let companion = LampWritingWorkspace.url(libraryRootURL: root, writingID: id).appendingPathComponent("Notes.txt")
        if !draft {
            try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Opening", content: text, isEditable: true
            ))
            if scenario == .plainText {
                try FileManager.default.createDirectory(at: companion.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data("Plain notes".utf8).write(to: companion)
            }
        }
        await model.refreshNow()
        let stored = try await model.library.personalDevotionals()
        let revision = model.devotionalsRevision
        let pool = TipTapEditorPool.shared
        var silent: TipTapEditorPage?
        if scenario == .unavailable || draft {
            // A file where the editor cache directory must go.
            try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
        } else {
            let page = sparePage(in: pool, root: root)
            silent = page
            // No reload follows, so the host never gets a ready message.
            page.prepareForReload()
        }
        defer { silent?.tearDown() }
        let hold = draft ? nil : WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        hold?.leave()
        defer { hold?.release() }
        let recording = WritingOpenTally.Recording()
        model.writings.summaries.testRecording = recording
        var controls: LampMeasure.EditorControls?
        recording.editorAppeared = { controls = $0 }
        defer { recording.editorAppeared = nil }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentViewController = nil; window.close() }
        let request = DevotionalEditorRequest(devotionalID: draft ? nil : id)
        let editor = DevotionalEditorView(request: request, model: model, windowStarted: .now - .seconds(1))
        let host = NSHostingController(rootView: editor.environmentObject(model).defaultAppStorage(temporary.defaults))
        window.contentViewController = host
        window.showOffScreen()
        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
        func bodyText() -> MeasuredTextView? {
            views(host.view).compactMap { $0 as? MeasuredTextView }.first { $0.measure != nil }
        }
        func draw() async {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            host.view.layoutSubtreeIfNeeded()
        }
        func drawUntil(_ condition: () -> Bool) async throws {
            while !condition() {
                try Task.checkCancellation()
                await draw()
            }
        }
        try await drawUntil { controls != nil }
        let actions = try #require(controls)
        if !draft {
            try await drawUntil { WritingChatTurns.waitingToOpen(id) == 1 }
            await draw()
            #expect(window.title == "Opening")
            #expect(views(host.view).contains { $0 is NSProgressIndicator })
            #expect(recording.deckMonitors.isEmpty)
            #expect(recording.workspaceMonitors.isEmpty)
            hold?.release()
        }
        // Preparation runs off the main actor. Wait for a mounted surface
        // before draining the deferred failure or switching the editor.
        try await drawUntil { bodyText() != nil || views(host.view).contains { $0 is WKWebView } }
        if let silent {
            try #require(silent.owner != nil)
            #expect(silent.owner?.lastKnownMarkdown == text)
            #expect(silent.owner?.hasLoadedContent == false)
            if scenario == .plainText {
                let note = try #require(actions.documentIDs().first)
                actions.select(note)
            } else {
                actions.showMarkdown()
            }
        }
        await draw()
        await draw()
        let field = try #require(bodyText())
        try await drawUntil { recording.mounted.contains(.details) }
        let title = try #require(views(host.view).compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == "Untitled"
        })
        #expect(title.isEnabled)
        #expect(field.isEditable)
        #expect(window.makeFirstResponder(field))
        #expect(field.string == (draft ? "" : scenario == .plainText ? "Plain notes" : text))
        #expect(window.title == (draft ? "New Writing" : "Opening"))
        #expect(recording.workspaceMonitors.count == 1)
        #expect(recording.workspaceMonitors == recording.deckMonitors)
        if !draft { #expect(recording.deckMonitors == [id]) }
        window.contentViewController = nil
        if !draft {
            while WritingChatTurns.isHeld(id) {
                try Task.checkCancellation()
                await Task.yield()
            }
        }
        #expect(model.devotionalsRevision == revision)
        #expect(try await model.library.personalDevotionals() == stored)
        if scenario == .plainText {
            #expect(try String(contentsOf: companion, encoding: .utf8) == "Plain notes")
        }
    }
    #endif

    @Test func undoImmediatelyAfterOpeningCannotEraseTheStoredWriting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.undo.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Opening", content: text, isEditable: true
        ))
        await model.refreshNow()
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        try await waitUntil("the spare can load a writing") { page.canLoad || page.isUnfitForReuse }
        try #require(page.canLoad)
        TipTapEditorPool.shared.giveBack(page)
        // Count only this host's commands, after the pool emptied the spare.
        let installed = await evaluate(page.webView, """
            (() => {
              const api = window.editorAPI;
              window.handOffs = [0, 0, 0];
              ['load', 'setContent', 'getContent'].forEach((name, i) => {
                const original = api[name];
                api[name] = function (...args) {
                  window.handOffs[i]++;
                  return original.apply(this, args);
                };
              });
              return true;
            })()
            """) as? Bool
        try #require(installed == true)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1100, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: WritingEditor(request: .init(devotionalID: id))
            .environmentObject(model).defaultAppStorage(temporary.defaults))
        window.showOffScreen()
        try await waitUntil("the writing's read-back") {
            guard let owner = page.owner else { return false }
            return owner.hasLoadedContent && !owner.awaitingReadBack && owner.lastKnownMarkdown == text
        }
        page.markUnfitForReuse()
        let owner = try #require(page.owner)
        let commands = await evaluate(page.webView, "window.handOffs.slice()") as? [Int]
        #expect(commands == [1, 0, 1])
        #expect(await undoDepth(page.webView) == 0)
        let before = await evaluate(page.webView, "window.editorAPI.getContent()") as? String
        try #require(before == text)
        await holdTimers(page.webView)
        // ProseMirror takes the key with nothing to undo, so the text is the test.
        _ = await press(page.webView)
        let after = await evaluate(page.webView, "window.editorAPI.getContent()") as? String
        await runHeldTimers(page.webView)
        let ask = try #require(WritingChatTurns.askStored(id).open.first)
        #expect(await ask.ask() == .stored)
        let stored = try await model.library.personalDevotionals().first { $0.id == id }
        #expect(after == before)
        #expect(owner.currentText?() == text)
        #expect(stored?.content == text)
        window.contentView = nil
        try await waitUntil("the editor releases its writing") {
            WritingChatTurns.askStored(id).leaving.isEmpty && page.owner == nil
        }
    }

    private func undoDepth(_ view: WKWebView) async -> Int? {
        await evaluate(view, """
            document.querySelector('.ProseMirror').editor.state['history$'].done.eventCount
            """) as? Int
    }

    @Test(arguments: [false, true])
    func onlyAnUncancelledNavigationFailsThePage(provisional: Bool) {
        let view = WKWebView()
        let page = TipTapEditorPage(webView: view, key: .init(
            libraryRootURL: FileManager.default.temporaryDirectory, compact: false
        ))
        let owner = TipTapEditorCoordinator(mediaScopeID: "writing")
        var failures = 0
        owner.onLoadFailure = { failures += 1 }
        owner.onContentChanged = { _ in Issue.record("Failed page delivered text") }
        owner.setContent(text)
        owner.attach(page)
        defer { owner.detach() }
        func fail(_ code: URLError.Code) {
            if provisional {
                page.webView(view, didFailProvisionalNavigation: nil, withError: URLError(code))
            } else {
                page.webView(view, didFail: nil, withError: URLError(code))
            }
        }
        fail(.cancelled)
        #expect(!page.isUnfitForReuse)
        #expect(failures == 0)
        fail(.cannotOpenFile)
        fail(.cannotOpenFile)
        #expect(page.isUnfitForReuse)
        #expect(failures == 1)
        owner.becomeReady()
        #expect(!owner.awaitingReadBack)
        #expect(!owner.hasLoadedContent)
        #expect(owner.lastKnownMarkdown == text)
    }

    /// Open Link on a web link with no network fails in the page's main frame.
    @Test func aFailedLinkLeavesALoadedPageWithItsWriting() async throws {
        let (owner, webView) = try await editor()
        defer { owner.detach() }
        var failures = 0
        var delivered = ""
        owner.onLoadFailure = { failures += 1 }
        owner.onContentChanged = { delivered = $0 }
        let page = try #require(webView.navigationDelegate as? TipTapEditorPage)
        page.webView(webView, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
        page.webView(webView, didFail: nil, withError: URLError(.cannotFindHost))
        #expect(failures == 0)
        #expect(!page.isUnfitForReuse)
        #expect(owner.hasLoadedContent)
        _ = await evaluate(webView, "window.editorAPI.insertHorizontalRule(); true")
        try await waitUntil("the edit after the failed link") { delivered.contains("---") }
    }

    @Test func aPageThatDiedBeforeAttachmentReportsFailure() async {
        let view = WKWebView()
        let page = TipTapEditorPage(webView: view, key: .init(
            libraryRootURL: FileManager.default.temporaryDirectory, compact: false
        ))
        page.webViewWebContentProcessDidTerminate(view)
        let owner = TipTapEditorCoordinator(mediaScopeID: "writing")
        var failures = 0
        owner.onLoadFailure = { failures += 1 }
        owner.attach(page)
        defer { owner.detach() }
        #expect(failures == 0)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(failures == 1)
    }

    @Test func anUnfitSpareIsDiscardedAtCheckout() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = TipTapEditorPool()
        let spare = sparePage(in: pool, root: root)
        defer { spare.tearDown() }
        spare.prepareForReload()
        spare.webViewWebContentProcessDidTerminate(spare.webView)
        let next = pool.page(libraryRootURL: root, compact: false)
        defer { next.tearDown() }
        #expect(next !== spare)
        #expect(spare.webView.navigationDelegate == nil)
        #expect(!next.isUnfitForReuse)
    }

    @Test func aPooledPageStaysHiddenAndSilentBetweenWritings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = TipTapEditorPool.shared
        let page = pool.page(libraryRootURL: root, compact: false)
        try await waitUntil("the page can be reused") { page.canLoad || page.isUnfitForReuse }
        try #require(page.canLoad)
        for (index, words) in ["A", "B", "A", ""].enumerated() {
            if index > 0 {
                let next = pool.page(libraryRootURL: root, compact: false)
                try #require(next === page)
                #expect(next.webView.isHidden)
            }
            let owner = TipTapEditorCoordinator(mediaScopeID: "writing-\(index)")
            let key = UUID().uuidString
            owner.documentKey = key
            var held = words
            owner.currentText = { held }
            owner.onContentChanged = { held = $0 }
            owner.attach(page)
            #expect(page.webView.isHidden)
            #expect(!owner.hasLoadedContent)
            owner.flush { }
            await pageHasAnswered(page.webView)
            #expect(held == words)
            owner.setContent(words)
            try await waitUntil("this writing's text") { owner.hasLoadedContent }
            #expect(await evaluate(page.webView, "window.editorAPI.getContent()") as? String == words)
            #expect(await undoDepth(page.webView) == 0)
            if words.isEmpty {
                page.markUnfitForReuse()
                _ = await evaluate(page.webView, "window.editorAPI.insertHorizontalRule(); true")
            }
            page.webView.isHidden = false
            let giveUps = holdingGiveUps { owner.detach() }
            try await waitUntil("the page returns to the pool") { !PageReleaseReads.shared.isOwed(key) }
            #expect(page.webView.isHidden)
            for giveUp in giveUps { giveUp() }
            if words.isEmpty { #expect(held.contains("---")) } else { #expect(held == words) }
        }
    }

    /// A coordinator on a fresh page holding `markdown` (`text` unless
    /// said), ready. Shared with the page-text tests, in this suite so the
    /// pages never run side by side.
    func editor(_ markdown: String? = nil) async throws -> (TipTapEditorCoordinator, WKWebView) {
        let text = markdown ?? self.text
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        coordinator.attach(page)
        try await waitUntil("the page is ready") { page.isReady }
        coordinator.setContent(text)
        // Loaded, and read back: what the page made of it is known, so a
        // restyling is told from an edit.
        try await waitUntil("the text is on the page") { coordinator.hasLoadedContent }
        return (coordinator, page.webView)
    }

    /// The page's answer to `script`, or nil once the test is cancelled: a
    /// page that never answers holds the suite only until its time limit,
    /// which cancels the test, and not past it.
    func evaluate(_ webView: WKWebView, _ script: String) async -> Any? {
        let answer = Answer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                webView.evaluateJavaScript(script) { result, _ in answer.give(result) }
            }
        } onCancel: {
            Task { @MainActor in answer.give(nil) }
        }
    }

    /// One answer, given once: by the page, or by cancellation, whichever
    /// comes first. On the main actor, as WebKit's answers are.
    @MainActor final class Answer {
        private var continuation: CheckedContinuation<Any?, Never>?
        private var given = false
        func wait(_ continuation: CheckedContinuation<Any?, Never>) {
            if given { continuation.resume(returning: nil) } else { self.continuation = continuation }
        }
        func give(_ result: Any?) {
            guard !given else { return }
            given = true
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    /// Waits until `condition` holds, however long a loaded machine takes
    /// to get there: what is tested is what the page and the coordinator do,
    /// not how soon. A 30-second deadline here was a ceiling full-suite runs
    /// reached, failing tests whose answer had not changed. The suite's time
    /// limit is the only bound, against a page that never answers at all,
    /// and the wait it cut short is named.
    func waitUntil(_ what: String, _ condition: @MainActor () async -> Bool) async throws {
        while !(await condition()) {
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                Issue.record("Gave up waiting until \(what)")
                throw error
            }
        }
    }

    /// Holds the page's timers (`setTimeout` with a delay) until
    /// `runHeldTimers`, so its debounced report goes out when the test says,
    /// not after 300 ms of a clock a loaded machine stretches. A check that
    /// nothing is delivered then fires the timer before it looks, rather
    /// than sleeping and hoping the timer has run. Pages are pooled: every
    /// hold is ended by `runHeldTimers`, which puts the page's own timers
    /// back.
    func holdTimers(_ webView: WKWebView) async {
        _ = await evaluate(webView, """
            (() => {
              const set = window.setTimeout, clear = window.clearTimeout;
              const held = new Map();
              let next = -1;
              window.setTimeout = function (fn, ms, ...args) {
                if (!(ms > 0) || typeof fn !== 'function') return set.call(window, fn, ms, ...args);
                const id = next--;
                held.set(id, () => fn(...args));
                return id;
              };
              window.clearTimeout = function (id) {
                if (held.has(id)) { held.delete(id); } else { clear.call(window, id); }
              };
              window.__lampRunHeldTimers = () => {
                window.setTimeout = set;
                window.clearTimeout = clear;
                delete window.__lampRunHeldTimers;
                const due = [...held.values()];
                held.clear();
                due.forEach(run => run());
                return due.length;
              };
              return true;
            })()
            """)
    }

    /// Fires every timer `holdTimers` held, puts the page's timers back, and
    /// returns once whatever they posted has reached the host: a page's
    /// messages arrive before a later script's answer. The count fired.
    @discardableResult
    func runHeldTimers(_ webView: WKWebView) async -> Int {
        let fired = await evaluate(webView, "window.__lampRunHeldTimers ? window.__lampRunHeldTimers() : -1") as? Int ?? -1
        await pageHasAnswered(webView)
        return fired
    }

    private func marksShown(_ webView: WKWebView) async -> Int {
        await evaluate(webView, "document.querySelectorAll('.review-mark').length") as? Int ?? -1
    }

    /// ⌘Z in the page, as the keyboard sends it, or ⇧⌘Z; true where the
    /// page took it, as its history does.
    private func press(_ webView: WKWebView, redo: Bool = false) async -> Bool {
        await evaluate(webView, """
            (() => {
              const target = document.querySelector('.ProseMirror');
              target.focus();
              return !target.dispatchEvent(new KeyboardEvent('keydown', {
                key: \(redo ? "'Z'" : "'z'"), code: 'KeyZ', keyCode: 90, metaKey: true,
                shiftKey: \(redo), bubbles: true, cancelable: true
              }));
            })()
            """) as? Bool == true
    }

    /// Marks that an undo took off the page come back, though the host
    /// works out the same marks it last sent. The host's answer to the
    /// page's "stale" was held back as already sent, and the marks stayed
    /// gone until the writing was opened again.
    @Test func marksAnUndoTookOffComeBack() async throws {
        let (coordinator, webView) = try await editor()
        defer { coordinator.detach() }
        let marked = "Alpha \(LampWritingReview.markStart)beta\(LampWritingReview.markEnd) gamma.\n\nDelta epsilon zeta."
        coordinator.onReviewMarksStale = { [weak coordinator] _ in
            // The session's answer: the same marks, as it works them out
            // from the same text.
            coordinator?.setReviewMarks(marked)
        }
        coordinator.setReviewMarks(marked)
        try await waitUntil("the mark is drawn") { await marksShown(webView) > 0 }

        // The same text written back as a whole-document replace — what the
        // host's binding write did after a restore — then undone.
        coordinator.setContent(text)
        await pageHasAnswered(webView)
        #expect(await press(webView), "the page took the undo")
        try await waitUntil("the mark is drawn again") { await marksShown(webView) > 0 }

        // And its redo, the same text again, takes them off once more:
        // they come back again.
        #expect(await press(webView, redo: true), "the page took the redo")
        try await waitUntil("the mark is drawn after the redo") { await marksShown(webView) > 0 }
    }

    /// A restore the page carried out is the text the coordinator knows, so
    /// the host writing the same text back hands nothing to the page — no
    /// whole-document replace for ⌘Z to undo.
    @Test func aRestoreThePageMadeIsTheTextTheCoordinatorKnows() async throws {
        let (coordinator, webView) = try await editor()
        defer { coordinator.detach() }
        let restored = "Alpha beta gamma.\n\nDelta eta zeta."
        var answer: TipTapRestore?
        coordinator.restoreWording(restored, expected: text) { answer = $0 }
        try await waitUntil("the page answers") { answer != nil }

        guard case .done(let held)? = answer else {
            Issue.record("restore answered \(String(describing: answer))")
            return
        }
        #expect(coordinator.lastKnownMarkdown == held, "the host's write of it is not news to the page")
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == held)

        // The host writes it back, as its binding does, by the rule
        // `updateNSView` keeps; then one ⌘Z takes the restore back.
        if held != coordinator.lastKnownMarkdown { coordinator.setContent(held) }
        await pageHasAnswered(webView)
        #expect(await press(webView))
        try await waitUntil("one undo takes the restore back") {
            await evaluate(webView, "window.editorAPI.getContent()") as? String == text
        }
    }
}

/// The writing page's column in the bundled page itself. In the one
/// serialized suite with every other page test: run beside the rest of the
/// suite, pages loading at once took longer than their wait.
extension TipTapReviewMarksPageTests {
    /// The column keeps its width as the type changes size: it narrowed
    /// with the type, which read as the margins closing in.
    @Test func theColumnKeepsItsWidthWhateverTheTextSize() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        coordinator.attach(page)
        defer { coordinator.detach() }
        page.webView.frame = NSRect(x: 0, y: 0, width: 1400, height: 900)
        try await waitUntil("the page is ready") { page.isReady }
        coordinator.setContent("Alpha beta gamma.")

        func columnWidth(at size: Double) async throws -> Double {
            coordinator.setFontSize(size)
            // The size's script runs before this read's: a page answers in
            // order, and the read lays the page out.
            await pageHasAnswered(page.webView)
            return try #require(await withCheckedContinuation { continuation in
                page.webView.evaluateJavaScript(
                    "document.getElementById('tiptap-editor').getBoundingClientRect().width"
                ) { result, _ in continuation.resume(returning: result as? Double) }
            })
        }
        let small = try await columnWidth(at: 13)
        let large = try await columnWidth(at: 24)

        #expect(small == large, "\(small) at 13, \(large) at 24")
        #expect(small == Double(TipTapEditorCoordinator.writingPageWidth), "the width the reading header takes")
    }
}

/// Where a pointer lands on a removal bar — the mark the agent leaves where
/// it deleted — in the bundled page itself.
extension TipTapReviewMarksPageTests {
    /// A pointer on the bar lands in the text beside it, as a drag across
    /// it must: landing in the bar, an uneditable box, WebKit put the
    /// selection at the line's start, or held it short of the bar.
    @Test func aPointerOnARemovalBarLandsInTheTextBesideIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        coordinator.attach(page)
        defer { coordinator.detach() }
        page.webView.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        try await waitUntil("the page is ready") { page.isReady }
        let text = "Alpha beta gamma delta.\n\nEpsilon zeta eta theta."
        coordinator.setContent(text)
        // Marks are drawn on text the coordinator has read back.
        try await waitUntil("the text is on the page") { coordinator.hasLoadedContent }
        // A point: a mark with nothing in it, after "gamma ".
        let marked = "Alpha beta gamma \(LampWritingReview.markStart)\(LampWritingReview.markEnd)delta.\n\nEpsilon zeta eta theta."
        coordinator.setReviewMarks(marked)
        try await waitUntil("the bar is drawn") {
            await evaluate(page.webView, "!!document.querySelector('.review-point')") as? Bool == true
        }

        let probe = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            page.webView.evaluateJavaScript("""
                (() => {
                  const bar = document.querySelector('.review-point');
                  if (!bar) return 'no bar';
                  const box = bar.getBoundingClientRect();
                  const y = box.top + box.height / 2;
                  const describe = (x) => {
                    const range = document.caretRangeFromPoint(x, y);
                    if (!range) return 'none';
                    const node = range.startContainer;
                    const inBar = node.nodeType === 1 ? !!node.closest('.review-point') : !!node.parentElement.closest('.review-point');
                    const text = node.nodeType === 3 ? node.textContent : (node.textContent || '').slice(0, 30);
                    return (inBar ? 'IN-BAR ' : '') + node.nodeName + ':' + range.startOffset + ':' + JSON.stringify(text);
                  };
                  return [box.left, box.width, describe(box.left + box.width / 2), describe(box.left - 1), describe(box.right + 1)].join(' | ');
                })()
                """) { result, _ in continuation.resume(returning: result as? String) }
        }
        // The bar's middle, and either side of it, all land in the text.
        let landings = try #require(probe).components(separatedBy: " | ").dropFirst(2)
        #expect(landings.count == 3, "\(probe ?? "")")
        // Right beside the bar: the end of the text before it, the start
        // of the text after it, or the paragraph's boundary either side of
        // it (the bar is its second child). Never inside it, and never the
        // line's start.
        let beside: Set<String> = [
            #"#text:17:"Alpha beta gamma ""#, #"#text:0:"delta.""#,
            #"P:1:"Alpha beta gamma delta.""#, #"P:2:"Alpha beta gamma delta.""#,
        ]
        for landing in landings {
            #expect(beside.contains(landing), "\(landing) in \(probe ?? "")")
        }
    }
}

/// The count in the review menu against the ✓s the bundled page puts in the
/// margin. They are worked out apart, the count by core from the Markdown
/// and the ✓s by the page from its own document, one beside each block with
/// something to read; over a tight list they disagreed, "1 to Review" beside
/// a ✓ on each of four bullets (owner, 2026-12-04).
extension TipTapReviewMarksPageTests {
    @Test func theCountIsTheChecksInTheMargin() async throws {
        let bullets = [
            "For those who mourn today, that they may know the nearness of the Lord who wept.",
            "For the family gathered here, that grief may not cut them off from hope.",
            "For all of us, that we may number our days and gain a heart of wisdom.",
            "For the church, that she may hold the living and the dead in one communion.",
        ]
        let list = { (marker: String) in bullets.map { marker + $0 }.joined(separator: "\n") }
        let numbered = bullets.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        // Each a turn's before and after, every block it touched touched in
        // one stretch, so a block holds one passage and one ✓ each. The
        // last three from Codex's review of the count.
        let turns: [(name: String, old: String, new: String, checks: Int)] = [
            ("a list written in", "Let us pray.\n\nAmen.", "Let us pray.\n\n\(list("- "))\n\nAmen.", 4),
            ("a numbered list written in", "Let us pray.\n\nAmen.", "Let us pray.\n\n\(numbered)\n\nAmen.", 4),
            ("a heading over its paragraph", "Kept.", "## A new heading\nAnd a new paragraph under it.\n\nKept.", 2),
            ("a table written in", "Before.\n\nAfter.",
             "Before.\n\n| Name | Role |\n| --- | --- |\n| Ruth | Gleaner |\n\nAfter.", 4),
            ("two paragraphs written in", "Kept.", "First new paragraph.\n\nSecond new paragraph.\n\nKept.", 2),
            ("words taken out at an item's end", "- First item. DeleteMe\n- Original item.", "- First item.\n- Replaced item.", 1),
            ("a table straight under a paragraph line", "Introduction.\n| OldA | OldB |\n| --- | --- |\n| C | D |",
             "Introduction.\n| NewA | NewB |\n| --- | --- |\n| C | D |", 2),
            ("a table of only a head row", "Kept.", "Kept.\n\n| A | B |\n| --- | --- |", 2),
        ]
        for turn in turns {
            let (coordinator, webView) = try await editor(turn.new)
            defer { coordinator.detach() }
            let drawing = LampWritingReview(writingID: "w")
                .markingAssistantChange(from: turn.old, to: turn.new)
                .drawing(in: turn.new)
            let marked = try #require(drawing.markedMarkdown.map { LampWritingReviewMarkdown.drawable($0) }, "\(turn.name)")
            var drawn: Bool?
            coordinator.onReviewMarksDrawn = { _ in drawn = true }
            coordinator.onReviewMarksRejected = { _ in drawn = false }
            coordinator.onReviewMarksPartlyDrawn = { _, _ in drawn = false }
            coordinator.setReviewMarks(marked, changes: drawing.changes)
            try await waitUntil("\(turn.name) is drawn") { drawn != nil }
            #expect(drawn == true, "\(turn.name): every mark drawn")
            let checks = await evaluate(webView, "document.querySelectorAll('.review-clear').length") as? Int
            #expect(checks == turn.checks, "\(turn.name): ✓s in the margin")
            #expect(drawing.passageCount == checks, "\(turn.name): the count is the ✓s")
        }
    }
}

/// A block's ✓ pressed in the bundled page, cleared by the session as the
/// editor clears it: a word taken out at the end of a list item is drawn
/// at the next item's start, and that item's ✓ takes it. It took only the
/// item's own lines, the place stayed at the end of the line above, and
/// the page drew it and its ✓ again after every press.
extension TipTapReviewMarksPageTests {
    @Test func aChecksPressTakesThePlaceDrawnBesideIt() async throws {
        // Each: the turn, the ✓s before, and the passages left once the
        // second item's ✓ is pressed. The last two from Codex's review of
        // the fix: a place inside a bold run's closing marks, and a loose
        // list, whose place above is drawn on the item above and stays.
        let turns: [(name: String, old: String, new: String, checks: Int, left: Int)] = [
            ("a tight list", "- First item. DeleteMe\n- Original item.", "- First item.\n- Replaced item.", 1, 0),
            ("a bold item", "- **First. DeleteMe**\n- Second.", "- **First.**\n- Second.", 1, 0),
            ("a loose list", "- First item. DeleteMe\n\n- Original item.", "- First item.\n\n- Replaced item.", 2, 1),
        ]
        for turn in turns {
            try await press(turn)
        }
    }

    private func press(_ turn: (name: String, old: String, new: String, checks: Int, left: Int)) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampWritingReviewStore(rootURL: root)
        let id = "check-\(UUID().uuidString)"
        let new = turn.new
        let before = LampWritingReview(writingID: id).markingAssistantChange(from: turn.old, to: new)
        try store.save(before)
        let counted = before.passageCount(in: new)
        let session = WritingReviewSession(obligations: { WritingReviewObligations(fileURL: nil) })
        let following = Task { await session.follow(writingID: id, text: new, libraryRootURL: root, isShown: true) }
        defer { following.cancel() }
        try await waitUntil("\(turn.name): the marks are counted") { session.count == counted }

        let (coordinator, webView) = try await editor(new)
        defer { coordinator.detach() }
        func show() async throws {
            let drawing = try store.review(writingID: id).drawing(in: new)
            var drawn = false
            coordinator.onReviewMarksDrawn = { _ in drawn = true }
            coordinator.setReviewMarks(drawing.markedMarkdown.map { LampWritingReviewMarkdown.drawable($0) }, changes: drawing.changes)
            if drawing.markedMarkdown != nil { try await waitUntil("\(turn.name): the marks are drawn") { drawn } }
            await pageHasAnswered(webView)
        }
        func checks() async -> Int? {
            await evaluate(webView, "document.querySelectorAll('.review-clear').length") as? Int
        }
        try await show()
        #expect(await checks() == turn.checks, "\(turn.name): ✓s before")
        #expect(counted == turn.checks, "\(turn.name): the count is the ✓s")
        #expect(await evaluate(webView, "!!document.querySelectorAll('li')[1].querySelector('.review-clear')") as? Bool == true,
                "\(turn.name): a ✓ beside the second item")

        var asked: TipTapReviewClear?
        coordinator.onReviewClear = { clear in
            asked = clear
            session.clear(markedMarkdown: clear.marked, pageText: clear.pageText, wholeBlock: true)
        }
        _ = await evaluate(webView, "document.querySelectorAll('li')[1].querySelector('.review-clear button').click(), true")
        try await waitUntil("\(turn.name): the page asks") { asked != nil }
        // The page takes it off at once, as the press lands.
        #expect(await checks() == turn.left, "\(turn.name): ✓s as pressed")
        // And the clear made of what it asked leaves only that to draw.
        try await waitUntil("\(turn.name): the clear is written") {
            (try? store.review(writingID: id)) != before
        }
        let left = try store.review(writingID: id).passageCount(in: new)
        #expect(left == turn.left, "\(turn.name): passages left")
        // Waited for only once it is so: otherwise until the suite's limit.
        if left == turn.left { try await waitUntil("\(turn.name): the count drops") { session.count == turn.left } }
        try await show()
        #expect(await checks() == turn.left, "\(turn.name): ✓s drawn again")
    }
}
