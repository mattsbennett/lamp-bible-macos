import AppKit
import Foundation
import GRDB
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing
import WebKit
@testable import LampBibleMac

/// What a page holds once it is given another text, another editor, or has
/// to load again. In the review-marks suite, which is serialized, so no two
/// pages run side by side.
extension TipTapReviewMarksPageTests {
    // MARK: Words the page keeps

    /// Backspacing over the first footnote's number leaves its words above
    /// every number in the block. They are still that footnote's.
    @Test func deletingTheFirstFootnotesNumberKeepsItsWords() async throws {
        let start = "One[^a] and two[^b].\n\n[^a]: Keep *these* words.\n\n[^b]: Other."
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)", start)
        defer { coordinator.detach() }
        let left = await evaluate(webView, """
            (() => {
              window.editorAPI.focus();
              const number = document.querySelector('.footnote-definition').firstChild;
              document.getSelection().setBaseAndExtent(number, 0, number, 4);
              document.dispatchEvent(new Event('selectionchange'));
              document.execCommand('delete');
              return document.querySelector('.footnote-definition').textContent;
            })()
            """) as? String
        try #require(left?.hasPrefix("Keep these words.") == true, "the number is deleted: \(left ?? "nil")")
        try await flushed(coordinator)
        #expect(box.held.contains("Keep *these* words."), "\(box.held)")
        #expect(box.held == start)
    }

    /// The page draws a picture from the media folder. The phone's page is
    /// allowed only pictures its app hands it, which on the Mac is none.
    @Test func aPictureInTheMediaFolderIsDrawn() async throws {
        let (coordinator, webView, _) = try await mediaEditor("![Pic](media/abc)\n\nAfter it.")
        defer { coordinator.detach() }
        try await waitUntil("the picture is settled") {
            await evaluate(webView, "document.querySelector('.ProseMirror img').complete") as? Bool == true
        }
        #expect(await evaluate(webView, "document.querySelector('.ProseMirror img').naturalWidth") as? Int == 1)
    }

    // MARK: A page that loads again

    /// Reload is in the page's own menu. It emptied the page under an editor
    /// whose text was on it, and the next read saved an empty writing.
    @Test(.timeLimit(.minutes(1))) func aLoadedPageIsNotReloadedUnderItsEditor() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        await holdTimers(webView)
        await typeInPage(webView)
        let page = try #require(coordinator.page), answers = PageDelegate(page)
        webView.navigationDelegate = answers
        defer { webView.navigationDelegate = page }
        webView.reload()
        try await waitUntil("the reload is answered") { !answers.given.isEmpty }
        // One allowed is done once the page is ready again, and one refused is
        // done now.
        if answers.given == [.allow] {
            try await waitUntil("the page is there again") {
                await evaluate(webView, "!!window.editorAPI && !window.__lampRunHeldTimers") as? Bool == true
            }
        }
        try await flushed(coordinator)
        #expect(answers.given == [.cancel])
        #expect(box.held.contains("Alpha") && box.held.contains("---"), "\(box.delivered)")
        await runHeldTimers(webView)
    }

    /// The page's own answers to what it is asked to load, noted, and what a
    /// test does as its process ends. Everything else goes to the page.
    private final class PageDelegate: NSObject, WKNavigationDelegate {
        let page: TipTapEditorPage
        var given: [WKNavigationActionPolicy] = []
        var processEnded: (() -> Void)?
        init(_ page: TipTapEditorPage) { self.page = page }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            page.webView(webView, decidePolicyFor: action) { [self] in
                given.append($0)
                decisionHandler($0)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            page.webView(webView, didFinish: navigation)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            page.webViewWebContentProcessDidTerminate(webView)
            processEnded?()
        }
    }

    /// Its menu does not offer the Reload it refuses.
    @Test func thePagesMenuHasNoReload() throws {
        let menu = NSMenu(), reload = NSMenuItem(title: "Reload", action: nil, keyEquivalent: "")
        reload.identifier = .init("WKMenuItemIdentifierReload")
        menu.addItem(withTitle: "Copy", action: nil, keyEquivalent: "")
        menu.addItem(reload)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        TipTapWebView().willOpenMenu(menu, with: event)
        #expect(menu.items.map(\.title) == ["Copy"])
    }

    /// Ends the page's process, as the system does when memory is short.
    private func endProcess(of webView: WKWebView) throws {
        let process = try #require(webView.value(forKey: "_webProcessIdentifier") as? Int32)
        try #require(process > 0)
        kill(process, SIGKILL)
    }

    /// A page whose process ended comes back with every edit it had reported,
    /// and nothing read meanwhile is taken for the writing. What was typed
    /// and not reported went with the page, so until it is back it isn't said
    /// to have given all its words.
    @Test(.timeLimit(.minutes(1))) func aPageWhoseProcessEndedComesBackWithWhatWasReported() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        await typeInPage(webView)
        try await waitUntil("the edit is reported") { box.held.contains("---") }
        let reported = box.held
        // The caret, as a note's page reports it.
        _ = await evaluate(webView, "window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'focusChanged', focused: true }); true")
        #expect(coordinator.mayHoldTyping)
        let page = try #require(coordinator.page), delegate = PageDelegate(page)
        webView.navigationDelegate = delegate
        defer { webView.navigationDelegate = page }
        var known: [Bool] = []
        delegate.processEnded = { coordinator.flush(answered: { known.append($0) }) }
        try endProcess(of: webView)
        try await waitUntil("the page is gone") { !known.isEmpty }
        #expect(known == [false])
        #expect(box.held == reported)
        try await waitUntil("the page is back") { coordinator.hasLoadedContent }
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == reported)
        try await flushed(coordinator)
        #expect(box.held == reported && box.deliveries == 1, "\(box.delivered)")
        // And it takes an edit, which is saved as any is.
        await typeInPage(webView)
        try await flushed(coordinator)
        #expect(box.deliveries == 2)
    }

    /// One that never comes back says so once: no later read can bring the
    /// words, and a note's tab waiting for them would never close.
    @Test func aPageThatNeverComesBackIsMissedOnce() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        var failures = 0
        coordinator.onLoadFailure = { failures += 1 }
        _ = await evaluate(webView, "window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'focusChanged', focused: true }); true")
        // Ended twice, the second time before its text is back.
        coordinator.webViewWebContentProcessDidTerminate(webView)
        coordinator.webViewWebContentProcessDidTerminate(webView)
        #expect(failures == 1)
        var known: [Bool] = []
        for _ in 0..<2 { coordinator.flush(answered: { known.append($0) }) }
        #expect(known == [false, true])
        #expect(box.deliveries == 0)
    }

    // MARK: A page passed on

    /// An edit the page is still waiting to report goes out as it stops
    /// being edited: to its own editor, and never to the next one, which
    /// reads another writing in the same page. Nor where the pool could not
    /// empty the page, which then reports it to the next editor's `setMode`.
    @Test(arguments: [true, false])
    func aWaitingEditGoesToItsOwnEditorOnly(emptied: Bool) async throws {
        let (first, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        let page = try #require(first.page)
        await holdTimers(webView)
        await typeInPage(webView)
        #expect(box.deliveries == 0)
        first.setViewMode(.read)
        await pageHasAnswered(webView)
        #expect(box.held.contains("---") && box.deliveries == 1, "\(box.delivered)")

        first.setViewMode(.edit)
        await typeInPage(webView)
        if !emptied {
            _ = await evaluate(webView, """
                (() => {
                  const load = window.editorAPI.load;
                  window.editorAPI.load = () => { window.editorAPI.load = load; throw new Error('not emptied'); };
                  return true;
                })()
                """)
        }
        first.documentKey = nil
        first.detach()
        let next = TipTapEditorCoordinator(mediaScopeID: "page-test")
        defer { next.detach() }
        var reached: [String] = []
        next.currentText = { "Another writing." }
        next.onContentChanged = { reached.append($0) }
        next.setViewMode(.read)
        next.setContent("Another writing.")
        next.attach(page)
        try await waitUntil("the next writing is shown") { next.hasLoadedContent }
        await runHeldTimers(webView)
        #expect(reached.isEmpty)
        #expect(box.deliveries == 1, "\(box.delivered)")
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == "Another writing.")
    }

    // MARK: A newer copy

    #if DEBUG || LAMP_MEASURE
    /// The writing editor in a window of its own, off-screen, on a library
    /// holding one writing with `text` and one document beside it.
    @MainActor private final class OpenedWriting {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let id = UUID().uuidString
        let temporary = TemporaryDefaults("lamp.newer.")
        let recording = WritingOpenTally.Recording()
        let model: LibraryModel
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1100, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var controls: LampMeasure.EditorControls?
        var outline: URL {
            LampWritingWorkspace.url(libraryRootURL: root, writingID: id).appendingPathComponent("outline.md")
        }

        let moduleID: String
        /// The title's field, by what it holds.
        func titleField(_ title: String = "Opening") -> NSTextField? {
            views.compactMap { $0 as? NSTextField }.first { $0.stringValue == title }
        }

        /// Types a title over the one there.
        func retitle(from old: String = "Opening", to title: String) throws {
            let field = try #require(titleField(old))
            field.window?.makeFirstResponder(field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText(title, replacementRange: NSRange(location: 0, length: (old as NSString).length))
        }

        /// The writings other than the one opened: copies made of edits.
        var copies: [LampDevotional] { model.devotionals.filter { $0.id != id } }

        init(_ text: String, footnotes: String? = nil, moduleID: String = LampPersonalModule.writing.id) async throws {
            self.moduleID = moduleID
            model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
            try FileManager.default.createDirectory(at: outline.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: outline)
            if moduleID != LampPersonalModule.writing.id {
                _ = try await model.library.createEditableModule(
                    kind: .devotional, name: "Study", id: moduleID, renamedAt: 1_000)
            }
            try await store(text, footnotes: footnotes)
            model.writings.summaries.testRecording = recording
            recording.editorAppeared = { [weak self] in self?.controls = $0 }
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.contentView = NSHostingView(rootView: WritingEditor(request: .init(devotionalID: id))
                .environmentObject(model).defaultAppStorage(temporary.defaults))
            window.showOffScreen()
        }

        /// Stores a copy of the writing, as a sync does.
        func store(_ content: String, title: String = "Opening", footnotes: String? = nil) async throws {
            try await storeUnseen(content, title: title, footnotes: footnotes)
            await model.refreshNow()
        }

        /// The same, before the writings are read again: a save finds it first.
        func storeUnseen(_ content: String, title: String = "Opening", footnotes: String? = nil) async throws {
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: moduleID, moduleName: "My Writing",
                title: title, content: content, footnotes: footnotes, isEditable: true
            ))
        }

        private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        var views: [NSView] { window.contentView.map(views) ?? [] }

        /// The page showing `words`, once they are in it.
        func page(showing words: String) -> WKWebView? {
            views.compactMap { $0 as? TipTapWebView }.first {
                guard let owner = $0.page?.owner else { return false }
                return owner.hasLoadedContent && !owner.awaitingReadBack && owner.lastKnownMarkdown == words
            }
        }
    }

    private func close(_ opened: OpenedWriting) async throws {
        for case let web as TipTapWebView in opened.views { web.page?.markUnfitForReuse() }
        opened.window.contentView = nil
        try await waitUntil("the editor releases its writing") {
            WritingChatTurns.askStored(opened.id).leaving.isEmpty && !WritingChatTurns.isHeld(opened.id)
        }
        opened.recording.editorAppeared = nil
        opened.recording.newerCopyGoesIn = nil
        opened.window.close()
        opened.temporary.remove()
        try? FileManager.default.removeItem(at: opened.root)
    }

    private func shown(_ words: String, in opened: OpenedWriting) async throws -> WKWebView {
        try await waitUntil("the page shows \(words)") { opened.page(showing: words) != nil }
        return try #require(opened.page(showing: words))
    }

    /// The page names both schemes, or its scroll bar is white in dark mode.
    /// Asked again once the bundle has set its own background, which writes
    /// the host's style over.
    @Test(.timeLimit(.minutes(1))) func aLoadedPageStillNamesBothColourSchemes() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened)
        let scheme = "getComputedStyle(document.documentElement).colorScheme"
        #expect(await evaluate(page, scheme) as? String == "light dark")
        #expect(await evaluate(page, "window.editorAPI.setBackgroundColor('transparent'); \(scheme)") as? String == "light dark")
        try await close(opened)
    }

    /// A copy saved on another device replaces what the page showed, and Undo
    /// does not bring that back over it. What the writer does next is theirs
    /// to undo, in the Markdown view too.
    @Test(.timeLimit(.minutes(1))) func undoStopsAtANewerCopyOfTheWriting() async throws {
        let opened = try await OpenedWriting(text)
        _ = try await shown(text, in: opened)
        let newer = "Alpha beta gamma, from the phone.\n\nDelta epsilon zeta."
        try await opened.store(newer)
        let page = try await shown(newer, in: opened)
        #expect(await undoDepth(page) == 0)
        _ = await press(page)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == newer)

        try #require(opened.controls).showMarkdown()
        var field: MeasuredTextView?
        try await waitUntil("the Markdown view") {
            field = opened.views.compactMap { $0 as? MeasuredTextView }.first { $0.string == newer }
            return field != nil
        }
        field?.insertText("Typed. ", replacementRange: NSRange(location: 0, length: 0))
        let typed = try await shown("Typed. " + newer, in: opened)
        #expect(await undoDepth(typed) ?? 0 > 0)
        try await close(opened)
    }

    /// A key typed once the page was read, and before the newer copy is in
    /// it, is the writer's: kept in a copy with the text it was typed in and
    /// that text's own title and footnotes. The newer copy is what is stored
    /// and shown. The same as the copy of edits already kept is about to give
    /// way.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aKeyTypedAsANewerCopyGoesInIsKept(whileKeeping: Bool) async throws {
        let opened = try await OpenedWriting(text, footnotes: "The old note.")
        let page = try await shown(text, in: opened)
        await holdTimers(page)
        // Unreported, so the writing is found edited as the copy comes in.
        if whileKeeping { await typeInPage(page) }
        var asked = 0
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { page.evaluateJavaScript(Self.typing, completionHandler: nil) }
        }
        let newer = "Alpha beta gamma, from the phone.\n\nDelta epsilon zeta."
        try await opened.store(newer, title: "Newer", footnotes: "The new note.")
        try await waitUntil("the edits are kept and the newer copy is shown") {
            opened.page(showing: newer) != nil && opened.model.devotionals.count == 2
        }
        #expect(asked == 2)
        let kept = try #require(opened.model.devotionals.first { $0.id != opened.id })
        #expect(kept.title == "Opening (your edits)")
        #expect(kept.footnotes == "The old note.")
        #expect(kept.displayMarkdown.components(separatedBy: "---").count == (whileKeeping ? 3 : 2), "\(kept.displayMarkdown)")
        #expect(kept.displayMarkdown.contains("Alpha beta gamma."), "\(kept.displayMarkdown)")
        let stored = try await opened.model.library.personalDevotionals().first { $0.id == opened.id }
        #expect(stored?.displayMarkdown == newer && stored?.title == "Newer" && stored?.footnotes == "The new note.")
        #expect(opened.controls?.text() == newer)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == newer)
        #expect(await undoDepth(page) == 0)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// Quitting does not wait on a page that has stopped answering: the
    /// edits are in their copy, and the newer one goes in without it.
    @Test(.timeLimit(.minutes(1))) func theWayOutDoesNotWaitForAPageToTakeANewerCopy() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened)
        await holdTimers(page)
        await typeInPage(page)
        var asked = 0
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { page.evaluateJavaScript("while (true) {}", completionHandler: nil) }
        }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer)
        try await waitUntil("the page is asked") { asked == 1 }
        let controls = try #require(opened.controls)
        #expect(controls.text() != newer)
        controls.quit()
        try await waitUntil("the newer copy is in") { controls.text() == newer }
        let kept = try #require(opened.model.devotionals.first { $0.id != opened.id })
        #expect(kept.displayMarkdown.contains("---"))
        // Ended, the page answers all it was asked, with nothing.
        try endProcess(of: page)
        try await waitUntil("the writing is shown again") {
            opened.page(showing: newer) != nil || controls.showsMarkdown()
        }
        #expect(controls.text() == newer)
        try await close(opened)
    }

    private static let typing = "window.editorAPI.insertHorizontalRule(); true"

    /// Stops a page, as one busy with something else is stopped, until it is
    /// let go on: what it is sent meanwhile waits, and is answered in order.
    final class PageHold: NSObject, WKUIDelegate {
        private var goOn: (() -> Void)?
        var isHeld: Bool { goOn != nil }

        func hold(_ page: WKWebView) {
            page.uiDelegate = self
            page.evaluateJavaScript("alert('held'); true", completionHandler: nil)
        }

        func letGo() {
            goOn?()
            goOn = nil
        }

        func webView(
            _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            goOn = completionHandler
        }
    }

    /// Types a rule in the page, and has the editor save it over a copy that
    /// came in with the same words: at once, or by its autosave. Returns them.
    private func saveOverTheSame(
        in opened: OpenedWriting, _ page: WKWebView, atOnce: Bool = true
    ) async throws -> String {
        await typeInPage(page)
        let words = try #require(await evaluate(page, "window.editorAPI.getContent()") as? String)
        try await opened.storeUnseen(words)
        if atOnce {
            try #require(opened.controls).save()
        } else {
            try await flushed(#require((page as? TipTapWebView)?.page?.owner))
        }
        return words
    }

    enum Ask: CaseIterable { case look, lookAgain, save, saveAgain, keep }

    /// A page that stops answering as it is asked to take a newer copy is not
    /// waited for without end: the writing is looked at again as another copy
    /// comes in, and a keep says it failed. Its text stays, since it may hold
    /// typing. Once it does answer, that typing is kept, or the newest copy is
    /// shown.
    @Test(.timeLimit(.minutes(1)), arguments: Ask.allCases, [false, true])
    func aPageThatStopsAnsweringIsNotWaitedForWithoutEnd(_ ask: Ask, typed: Bool) async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        if ask == .keep { await typeInPage(page) }
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            guard asked == 1 else { return }
            if typed { page.evaluateJavaScript(Self.typing, completionHandler: nil) }
            hold.hold(page)
        }
        var newest = "Alpha beta gamma, from the phone."
        if ask == .save || ask == .saveAgain {
            newest = try await saveOverTheSame(in: opened, page)
        } else {
            try await opened.store(newest)
        }
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        limits[0]()
        if ask == .keep {
            try await waitUntil("the keep says it failed") { controls.keepingFailed() != nil }
        } else if ask != .look && ask != .save {
            newest = "Alpha beta gamma, from the phone again."
            try await opened.store(newest)
            try await waitUntil("the page is asked again") { asked == 2 }
        }
        #expect(hold.isHeld && (ask == .save || controls.text() != newest))
        hold.letGo()
        try await waitUntil("the newest copy is shown") {
            guard opened.page(showing: newest) != nil else { return false }
            return await self.undoDepth(page) == 0
        }
        #expect(controls.text() == newest && controls.keepingFailed() == nil)
        // Settled by the late answer itself, where nothing else was asked.
        if !typed, ask != .lookAgain, ask != .saveAgain { #expect(asked == 1) }
        let kept = opened.model.devotionals.filter { $0.id != opened.id }
        let isEdited = typed || ask == .saveAgain || ask == .keep
        let rules = (typed ? 1 : 0) + (ask == .look || ask == .lookAgain ? 0 : 1)
        #expect(kept.map { $0.displayMarkdown.components(separatedBy: "---").count - 1 } == (isEdited ? [rules] : []))
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == newest)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// The answer to a keep that failed does not settle the next one, tried
    /// again and still at work, or not yet begun: that keep would go on over
    /// the newer copy.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aLateAnswerDoesNotSettleTheKeepTriedAgain(beforeItBegins: Bool) async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        await typeInPage(page)
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { hold.hold(page) }
        }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer)
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        limits[0]()
        try await waitUntil("the keep says it failed") { controls.keepingFailed() != nil }
        controls.tryAgain()
        hold.letGo()
        if beforeItBegins { #expect(answeredInThisTurn(page) && asked == 1) }
        _ = try await shown(newer, in: opened)
        #expect(asked == 2)
        let kept = opened.model.devotionals.filter { $0.id != opened.id }
        #expect(kept.count == 1 && kept.first?.displayMarkdown.contains("---") == true)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// Whether the page answers all it was sent before the main queue runs
    /// anything more, a task just begun among it: WebKit's answers come by the
    /// run loop, which this runs from inside the queue's turn.
    private func answeredInThisTurn(_ page: WKWebView) -> Bool {
        var answered = false
        page.evaluateJavaScript("true") { _, _ in answered = true }
        for _ in 0..<2_000 where !answered {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return answered
    }

    /// The copy of the edits was deleted from the list after the keep failed.
    /// The page's late answer does not let the edits go from here too: they
    /// are kept again, in a new copy.
    @Test(.timeLimit(.minutes(1))) func aLateAnswerKeepsEditsWhoseCopyWasDeleted() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        await typeInPage(page)
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { hold.hold(page) }
        }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer)
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        limits[0]()
        try await waitUntil("the keep says it failed") { controls.keepingFailed() != nil }
        let deleted = try #require(opened.copies.first)
        try await opened.model.deletePersonalDevotional(id: deleted.id)
        try #require(opened.copies.isEmpty)
        hold.letGo()
        _ = try await shown(newer, in: opened)
        #expect(opened.copies.count == 1 && opened.copies.first?.displayMarkdown.contains("---") == true)
        #expect(opened.copies.first?.id != deleted.id)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// A title typed while a save waits for a page that has stopped is kept
    /// as the wait ends: the save turned its autosave away.
    @Test(.timeLimit(.minutes(1))) func aTitleTypedWhileASaveWaitsForThePageIsKept() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { hold.hold(page) }
        }
        let newer = try await saveOverTheSame(in: opened, page)
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        try opened.retitle(to: "Retitled")
        // Past the autosave's own pause, so nothing else is left to save the
        // title. Only a broken save needs this: one that works passes without.
        try await Task.sleep(for: .seconds(3))
        limits[0]()
        try await waitUntil("the title is kept") { !opened.copies.isEmpty }
        #expect(hold.isHeld)
        hold.letGo()
        try await waitUntil("the newer copy is shown") {
            guard opened.titleField() != nil, opened.page(showing: newer) != nil else { return false }
            return await self.undoDepth(page) == 0
        }
        #expect(opened.copies.map(\.title) == ["Retitled (your edits)"])
        await runHeldTimers(page)
        try await close(opened)
    }

    /// The page's late answer is about the copy it was asked to take, and one
    /// later still came in while it was waited for: that one is shown next.
    @Test(.timeLimit(.minutes(1))) func aLateAnswerIsFollowedByTheNewestCopy() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { hold.hold(page) }
        }
        try await opened.store("Alpha beta gamma, from the phone.")
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        let newest = "Alpha beta gamma, from the phone again."
        try await opened.store(newest)
        limits[0]()
        await Task.yield()
        #expect(asked == 1)
        hold.letGo()
        _ = try await shown(newest, in: opened)
        #expect(asked == 2 && opened.copies.isEmpty)
        try await close(opened)
    }

    /// The writing's module was deleted on another device while the page was
    /// asked, and a save moved the editor to a copy of its own in My Writing.
    /// The late answer is about the writing it left.
    @Test(.timeLimit(.minutes(1))) func aLateAnswerDoesNotReachARecoveredCopy() async throws {
        let opened = try await OpenedWriting(text, moduleID: "study")
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        var limits: [() -> Void] = [], asked = 0
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { hold.hold(page) }
        }
        try await opened.store("Alpha beta gamma, from the phone.")
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        limits[0]()
        // As a deletion on another device leaves it.
        try await opened.model.library.deleteEditableModule(id: "study")
        try await DatabaseQueue(path: LampLibrary.userDatabaseURL(inLibraryAt: opened.root).path).write {
            try $0.execute(sql: "UPDATE absent_writings SET deleted_here = 0")
        }
        try opened.retitle(to: "Retitled")
        controls.save()
        try await waitUntil("the editor holds the recovered copy") {
            opened.copies.first.map { WritingChatTurns.isHeld($0.id) } == true
        }
        let copy = try #require(opened.copies.first)
        // All as it was when the page was asked.
        try opened.retitle(from: "Retitled", to: "Opening")
        try #require(asked == 1 && hold.isHeld)
        hold.letGo()
        await pageHasAnswered(page)
        await pageHasAnswered(page)
        #expect(controls.text() == text)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == text)
        try await waitUntil("the title is saved") {
            opened.model.devotionals.first { $0.id == copy.id }?.title == "Opening"
        }
        #expect(opened.model.devotionals.map(\.displayMarkdown) == [text])
        await runHeldTimers(page)
        try await close(opened)
    }

    /// Behind the Markdown view the page is not what is typed in, so one that
    /// stops answering does not keep a newer copy from being shown there. The
    /// page has it once it answers.
    @Test(.timeLimit(.minutes(1))) func aNewerCopyIsShownInTheMarkdownViewOverAPageThatStopsAnswering() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        controls.showMarkdown()
        try await waitUntil("the Markdown view") { controls.showsMarkdown() }
        var limits: [() -> Void] = []
        controls.pageAnswers.schedule = { limits.append($1) }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = { hold.hold(page) }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer)
        try await waitUntil("the page is asked") { limits.count == 1 && hold.isHeld }
        #expect(controls.text() == text)
        limits[0]()
        try await waitUntil("the Markdown view shows it") {
            opened.views.contains { ($0 as? MeasuredTextView)?.string == newer }
        }
        #expect(hold.isHeld)
        hold.letGo()
        _ = try await shown(newer, in: opened)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == newer)
        #expect(controls.text() == newer && opened.model.devotionals.count == 1)
        try await close(opened)
    }

    /// An answer from a page let go of meanwhile says nothing of the page
    /// that replaced it, which holds typing of its own.
    @Test(.timeLimit(.minutes(1))) func aLateAnswerIsNotTakenForThePageThatReplacedIt() async throws {
        let opened = try await OpenedWriting(text)
        let first = try await shown(text, in: opened), controls = try #require(opened.controls)
        try await waitUntil("the document is listed") { controls.documentIDs().contains("outline.md") }
        let owner = try #require((first as? TipTapWebView)?.page?.owner)
        controls.pageAnswers.schedule = { _, _ in }
        let hold = PageHold()
        defer { hold.letGo() }
        var asked = 0
        opened.recording.newerCopyGoesIn = {
            asked += 1
            guard asked == 1 else { return }
            hold.hold(first)
            // Asked behind text on its way in, so the page is let go of
            // before the copy is sent to it.
            owner.setContent(self.text)
        }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer)
        try await waitUntil("the page is asked") { asked == 1 && hold.isHeld }
        controls.select("outline.md")
        try await waitUntil("the document is in front") {
            (opened.page(showing: self.text) as? TipTapWebView)?.page?.owner?.documentKey?.hasSuffix("/outline.md") == true
        }
        controls.select(nil)
        var second: WKWebView?
        try await waitUntil("another page shows the writing") {
            second = opened.page(showing: self.text)
            let shows = (second as? TipTapWebView)?.page?.owner
            return shows !== owner && shows?.documentKey == owner.documentKey
        }
        let page = try #require(second)
        await holdTimers(page)
        await typeInPage(page)
        #expect(asked == 1 && hold.isHeld)
        hold.letGo()
        try await waitUntil("the newer copy is shown") { opened.page(showing: newer) != nil }
        let kept = opened.model.devotionals.filter { $0.id != opened.id }
        #expect(kept.count == 1 && kept.first?.displayMarkdown.contains("---") == true)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// The page took the newer copy, and the title was typed in as it did:
    /// the page goes back to the text that title is for, and the two are kept
    /// together. The newer copy is not one Undo away from it.
    @Test(.timeLimit(.minutes(1))) func aPageGoesBackWhereTheEditorMovedOn() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened)
        // Every text the page is read as holding, from the first ask on.
        _ = await evaluate(page, """
            (() => {
              const read = window.editorAPI.getContent;
              window.__lampReads = [];
              window.editorAPI.getContent = () => {
                const text = read();
                window.__lampReads.push(text);
                return text;
              };
              return true;
            })()
            """)
        var asked = 0, depth: Int?
        opened.recording.newerCopyGoesIn = {
            asked += 1
            if asked == 1 { try? opened.retitle(to: "Retitled") } else { depth = await self.undoDepth(page) }
        }
        let newer = "Alpha beta gamma, from the phone."
        try await opened.store(newer, title: "Newer")
        _ = try await shown(newer, in: opened)
        let reads = try #require(await evaluate(page, "window.__lampReads") as? [String])
        let taken = try #require(reads.firstIndex(of: newer))
        #expect(asked == 2 && reads.dropFirst(taken + 1).first == text, "\(reads)")
        #expect(depth == 0)
        let kept = opened.model.devotionals.filter { $0.id != opened.id }
        #expect(kept.map(\.title) == ["Retitled (your edits)"] && kept.map(\.displayMarkdown) == [text])
        try await close(opened)
    }

    /// A save that finds a newer copy asks the page again where it would not
    /// take it: given other text meanwhile, there is nothing to keep; typed
    /// in, that typing is kept.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aSaveThatFindsANewerCopyAsksAgain(typed: Bool) async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened), controls = try #require(opened.controls)
        await holdTimers(page)
        var asks = 0, asked = 0
        controls.pageAnswers.schedule = { _, _ in asks += 1 }
        let hold = PageHold()
        defer { hold.letGo() }
        opened.recording.newerCopyGoesIn = {
            asked += 1
            guard asked == 1 else { return }
            if typed { page.evaluateJavaScript(Self.typing, completionHandler: nil) }
            hold.hold(page)
        }
        let newer = try await saveOverTheSame(in: opened, page)
        try await waitUntil("the page is asked") { asks == 1 && hold.isHeld }
        if !typed { (page as? TipTapWebView)?.page?.owner?.setContent(newer) }
        hold.letGo()
        try await waitUntil("the newer copy is shown") {
            guard asked == 2, opened.page(showing: newer) != nil else { return false }
            return await self.undoDepth(page) == 0
        }
        let kept = opened.model.devotionals.filter { $0.id != opened.id }
        #expect(kept.map { $0.displayMarkdown.components(separatedBy: "---").count - 1 } == (typed ? [2] : []))
        #expect(controls.text() == newer)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// A copy later still, stored while a save was showing the one it found,
    /// is shown after it: the look made as it came in stood back for the save.
    @Test(.timeLimit(.minutes(1))) func aSaveLooksForACopyLaterThanTheOneItShows() async throws {
        let opened = try await OpenedWriting(text)
        let page = try await shown(text, in: opened)
        let latest = "Alpha beta gamma, from the phone again."
        var asked = 0
        opened.recording.newerCopyGoesIn = {
            asked += 1
            guard asked == 1 else { return }
            try? await opened.store(latest)
            for _ in 0..<5 { await self.pageHasAnswered(page) }
        }
        // By the autosave, or its own pause would end in another save, which
        // finds the later copy.
        _ = try await saveOverTheSame(in: opened, page, atOnce: false)
        _ = try await shown(latest, in: opened)
        #expect(asked == 2 && opened.model.devotionals.count == 1)
        try await close(opened)
    }

    /// The file's version, chosen over the writer's own, is not one Undo
    /// away from the text it was chosen over.
    @Test(.timeLimit(.minutes(1))) func undoStopsAtTheFilesVersionOnceChosen() async throws {
        let opened = try await OpenedWriting(text)
        _ = try await shown(text, in: opened)
        let controls = try #require(opened.controls)
        try await waitUntil("the document is listed") { controls.documentIDs().contains("outline.md") }
        controls.select("outline.md")
        var held: WKWebView?
        try await waitUntil("its page is in front") {
            held = opened.page(showing: text)
            return (held as? TipTapWebView)?.page?.owner?.documentKey?.hasSuffix("/outline.md") == true
        }
        let page = try #require(held)
        await holdTimers(page)
        await typeInPage(page)
        let theirs = "Alpha beta gamma, from the phone."
        let change = try await LampWritingDocumentStore.mergeDownloaded(
            Data(theirs.utf8), modified: Date(timeIntervalSince1970: 3_000_000_000), at: opened.outline, fileManager: .default
        )
        try #require(change != nil)
        // Does nothing until the conflict is there to answer.
        try await waitUntil("the file's version is shown") {
            controls.useFile("outline.md")
            return opened.page(showing: theirs) != nil
        }
        #expect(await undoDepth(page) == 0)
        _ = await press(page)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == theirs)
        await runHeldTimers(page)
        try await close(opened)
    }

    /// The same for a document beside the writing. An edit the assistant made
    /// to it here can still be undone.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func undoStopsAtANewerVersionOfADocumentBesideIt(arrived: Bool) async throws {
        let opened = try await OpenedWriting(text)
        _ = try await shown(text, in: opened)
        let controls = try #require(opened.controls)
        try await waitUntil("the document is listed") { controls.documentIDs().contains("outline.md") }
        controls.select("outline.md")
        try await waitUntil("its page is in front") {
            (opened.page(showing: text) as? TipTapWebView)?.page?.owner?.documentKey?.hasSuffix("/outline.md") == true
        }
        let newer = "Alpha beta gamma, changed.\n\nDelta epsilon zeta."
        if arrived {
            let change = try await LampWritingDocumentStore.mergeDownloaded(
                Data(newer.utf8), modified: Date(timeIntervalSince1970: 3_000_000_000), at: opened.outline, fileManager: .default
            )
            try #require(change != nil)
        } else {
            try Data(newer.utf8).write(to: opened.outline, options: .atomic)
        }
        let page = try await shown(newer, in: opened)
        #expect(await undoDepth(page) == (arrived ? 0 : 1))
        await holdTimers(page)
        _ = await press(page)
        #expect(await evaluate(page, "window.editorAPI.getContent()") as? String == (arrived ? newer : text))
        await runHeldTimers(page)
        try await close(opened)
    }
    #endif

    /// Text the host puts in the page is an edit, which Undo takes back, or a
    /// newer copy, which it stops at: whether it goes in with the host's next
    /// update, or only if the page was left alone.
    @Test(arguments: [false, true], [false, true])
    func undoTakesBackAnEditAndStopsAtANewerCopy(arrived: Bool, ifUnchanged: Bool) async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let before = box.held, next = "Alpha beta gamma, from elsewhere."
        var selections = 0
        coordinator.onSelectionChanged = { _ in selections += 1 }
        await Task.yield()
        selections = 0
        box.held = next
        if ifUnchanged {
            var replaced: Bool?
            coordinator.replaceIfUnchanged(next, asNewDocument: arrived) { replaced = $0 }
            try await waitUntil("the page answers") { replaced != nil }
            #expect(replaced == true)
        } else {
            coordinator.setContent(next, asNewDocument: arrived)
            try await waitUntil("the text is in") { !coordinator.awaitingReadBack }
        }
        #expect(selections > 0, "the page's reports about the new text are taken")
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == next)
        _ = await press(webView)
        try await flushed(coordinator)
        #expect(box.held == (arrived ? next : before))
        // The writer's own edit after it is still theirs to undo.
        await typeInPage(webView)
        #expect(await undoDepth(webView) ?? 0 > 0)
    }

    enum Arrival: CaseIterable { case pushed, ifUnchanged, taken }

    /// The caret stays where the writer has it as a newer copy goes in, or
    /// at the end of a shorter one: the next key lands there, not at the
    /// start of the text.
    @Test(arguments: Arrival.allCases, [("Alpha and more.\n\nThe rest.", "Alpha! and more.\n\nThe rest."), ("Al", "Al!")])
    func theCaretStaysAsANewerCopyGoesIn(_ arrival: Arrival, copy: (String, String)) async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let caret = await evaluate(webView, """
            (() => {
              const page = document.querySelector('.ProseMirror');
              page.focus();
              document.getSelection().collapse(page.querySelector('p').firstChild, 5);
              document.dispatchEvent(new Event('selectionchange'));
              return page.editor.state.selection.head;
            })()
            """) as? Int
        try #require(caret == 6, "the caret is after the first word")
        var isIn = false
        switch arrival {
        case .pushed:
            box.held = copy.0
            coordinator.setContent(copy.0, asNewDocument: true)
            isIn = true
        case .ifUnchanged:
            box.held = copy.0
            coordinator.replaceIfUnchanged(copy.0, asNewDocument: true) { isIn = $0 }
        case .taken:
            coordinator.takeNewerCopy(copy.0) { isIn = $0; box.held = copy.0 }
        }
        try await waitUntil("the copy is in") { isIn && !coordinator.awaitingReadBack }
        #expect(await undoDepth(webView) == 0)
        _ = await evaluate(webView, "document.execCommand('insertText', false, '!')")
        try await flushed(coordinator)
        #expect(box.held == copy.1)
    }

    /// A newer copy that differs above the caret moves it with its text. The
    /// "!" is where the caret is, and where the next key is to land.
    @Test(arguments: [
        ("Above.\n\nOne two! three.", "New words.\n\nAbove.\n\nOne two! three."),
        ("Gone, all of it.\n\nAbove.\n\nOne two! three.", "Above.\n\nOne two! three."),
        ("One two! three.", "One and two! three."),
        // Added to, or taken from, a run of the same text.
        ("Amen.\n\nAmen.\n\nOne two! three.", "Amen.\n\nAmen.\n\nAmen.\n\nOne two! three."),
        ("So so so good! then.", "So so good! then."),
        // Changed only below, once with what is above the caret.
        ("One two! three.", "One two! three.\n\nMore."),
        ("Amen!", "Amen!\n\nAmen"),
        // Changed on both sides: as far in as it was.
        ("One two! three.", "Ones tw!os threes.")
    ], [false, true])
    func theCaretStaysByItsTextAsANewerCopyGoesIn(_ copy: (String, String), selecting: Bool) async throws {
        let paragraphs = copy.0.components(separatedBy: "\n\n")
        let index = try #require(paragraphs.firstIndex { $0.contains("!") })
        let offset = try #require(paragraphs[index].components(separatedBy: "!").first).count
        let (coordinator, webView, box) = try await keyedEditor(
            "doc-\(UUID().uuidString)", copy.0.replacingOccurrences(of: "!", with: ""))
        defer { coordinator.detach() }
        // Selected from the paragraph's start, the end that moves is the caret.
        let caret = await evaluate(webView, """
            (() => {
              const page = document.querySelector('.ProseMirror');
              page.focus();
              const text = page.querySelectorAll('p')[\(index)].firstChild;
              document.getSelection().setBaseAndExtent(text, \(selecting ? 0 : offset), text, \(offset));
              document.dispatchEvent(new Event('selectionchange'));
              return page.editor.state.selection.$head.parentOffset;
            })()
            """) as? Int
        try #require(caret == offset)
        let newer = copy.1.replacingOccurrences(of: "!", with: "")
        var taken: Bool?
        coordinator.takeNewerCopy(newer) { taken = $0; box.held = newer }
        try await waitUntil("the copy is in") { taken != nil }
        try #require(taken == true)
        _ = await evaluate(webView, "document.execCommand('insertText', false, '!')")
        try await flushed(coordinator)
        #expect(box.held == copy.1)
    }

    /// Asked to take a newer copy, the page is not held to have it until it
    /// says so: a redraw meanwhile would push the old text over it. And a
    /// page typed in, but not since the host took its text, takes it though
    /// its last read was given up on, or a slow page never would.
    @Test func aNewerCopyIsThePagesOnceItSaysSo() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        await typeInPage(webView)
        try await flushed(coordinator)
        let held = box.held
        await markNextRead(webView)
        givingUpAtOnce { coordinator.flush {} }
        var taken: [Bool] = []
        coordinator.takeNewerCopy("Newer.") { taken.append($0) }
        #expect(coordinator.lastKnownMarkdown == held)
        try await waitUntil("the page answers") { !taken.isEmpty }
        #expect(taken == [true] && coordinator.lastKnownMarkdown == "Newer.")
        box.held = "Newer."
        // Behind text still on its way in, and overtaken by other text.
        coordinator.setContent("Another.")
        coordinator.takeNewerCopy("Newest.") { taken.append($0) }
        try await waitUntil("the page answers again") { taken.count == 2 }
        #expect(taken == [true, true])
        coordinator.takeNewerCopy("Too late.") { taken.append($0) }
        coordinator.setContent("The host's own.")
        try await waitUntil("the page answers a third time") { taken.count == 3 }
        #expect(taken == [true, true, false])
        // No longer wanted once the page could take it.
        coordinator.setContent("The host's next.")
        coordinator.takeNewerCopy("Unwanted.", if: { false }) { taken.append($0) }
        try await waitUntil("the page answers a fourth time") { taken.count == 4 }
        #expect(taken == [true, true, false, false])
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == "The host's next.")
    }

    /// Passes on what a page is asked, and keeps back what it answers.
    private final class HeldAnswers: WKWebView {
        var page: WKWebView?
        private var answers: [() -> Void]? = []
        override func evaluateJavaScript(
            _ script: String, completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil
        ) {
            page?.evaluateJavaScript(script) { result, error in
                let answer = { completionHandler?(result, error) ?? () }
                if self.answers == nil { answer() } else { self.answers?.append(answer) }
            }
        }
        func release() {
            let held = answers ?? []
            answers = nil
            for answer in held { answer() }
        }
    }

    /// A style chosen while a newer copy goes in would be of that copy. It is
    /// offered again once the copy is in.
    @Test func nothingIsStyledWhileANewerCopyGoesIn() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)", "Alpha.")
        defer { coordinator.detach() }
        let caret = EditorWithCaret()
        coordinator.caret = caret
        _ = await evaluate(webView, """
            (() => {
              const page = document.querySelector('.ProseMirror');
              page.focus();
              document.getSelection().selectAllChildren(page.querySelector('p'));
              document.dispatchEvent(new Event('selectionchange'));
            })()
            """)
        coordinator.userContentController(
            WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": true]))
        try await waitUntil("the page has the caret") { caret.target == .visual }
        let held = HeldAnswers()
        held.page = webView
        coordinator.webView = held
        defer { coordinator.webView = webView }
        var taken: Bool?
        coordinator.takeNewerCopy("Newer.") {
            box.held = "Newer."
            taken = $0
        }
        #expect(coordinator.formatTarget == .none)
        coordinator.format("format.bold")
        // The menus are told on the main queue's next turn.
        await withCheckedContinuation { told in DispatchQueue.main.async { told.resume() } }
        #expect(taken == nil && caret.target == .none)
        held.release()
        try await waitUntil("the copy is in") { taken != nil }
        #expect(taken == true)
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == "Newer.")
        try await waitUntil("a style is offered again") { caret.target == .visual }
    }

    /// The caret can go just as a newer copy is sent, and the page says so of
    /// the text before it. It doesn't have the caret once the copy is in.
    @Test func aCaretLostAsANewerCopyGoesInStaysLost() async throws {
        let (coordinator, _, box) = try await keyedEditor("doc-\(UUID().uuidString)", "Alpha.")
        defer { coordinator.detach() }
        let caret = EditorWithCaret()
        coordinator.caret = caret
        var focus: [Bool] = []
        coordinator.onFocusChanged = { focus.append($0) }
        func say(_ focused: Bool) {
            coordinator.userContentController(WKUserContentController(), didReceive: PageReport(
                ["type": "focusChanged", "focused": focused, "token": -1]))
        }
        coordinator.userContentController(
            WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": true]))
        try await waitUntil("the page has the caret") { caret.target == .visual }
        box.held = "Newer."
        coordinator.setContent("Newer.", asNewDocument: true)
        try #require(coordinator.awaitingReadBack)
        say(false)
        #expect(focus == [true, false])
        try await waitUntil("the copy is in") { !coordinator.awaitingReadBack }
        await withCheckedContinuation { told in DispatchQueue.main.async { told.resume() } }
        #expect(coordinator.formatTarget == .none && caret.target == .none)
        // Given to a document that has gone, the caret isn't this one's.
        say(true)
        #expect(coordinator.formatTarget == .none && focus.last == false)
    }

    private static let picture = "![A map](lamp-media://page-test/map.png)"

    /// The document has moved to a copy, whose media folder is another, as
    /// its page is let go: the read is no older for the links having changed.
    @Test func wordsReadAsThePageIsLetGoReachACopyWithOtherLinks() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key, "Its words.\n\n" + Self.picture)
        let relink = { (text: String) -> String in text.replacingOccurrences(of: "//page-test/", with: "//copy/") }
        coordinator.onContentChanged = { box.held = relink($0) }
        await holdTimers(webView)
        await typeInPage(webView)
        box.held = relink(box.held)
        coordinator.relinking = { relink }
        let giveUps = holdingGiveUps { coordinator.detach() }
        try await waitUntil("the read is answered") { !PageReleaseReads.shared.isOwed(key) }
        #expect(box.held.contains("---") && box.held.contains("(lamp-media://copy/map.png)"))
        giveUps.forEach { $0() }
        _ = await runHeldTimers(webView)
    }

    /// The copy has no such picture, so the page is asked to take its text.
    /// It was typed in, but by the time it says so the document holds newer
    /// text from the Markdown view, which the page's words must not replace.
    @Test func aPageAskedToTakeACopysTextPutsNoneOverNewerMarkdown() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)", "Its words.\n\n" + Self.picture)
        defer { coordinator.detach() }
        let relink = { (text: String) -> String in text.replacingOccurrences(of: Self.picture, with: "A map") }
        await holdTimers(webView)
        await typeInPage(webView)
        let hold = PageHold()
        defer { hold.letGo() }
        hold.hold(webView)
        try await waitUntil("the page has stopped") { hold.isHeld }
        box.held = relink(box.held)
        coordinator.relinking = { relink }
        coordinator.followRelinking()
        coordinator.relinking = nil
        coordinator.giveRelinkedText()
        try #require(coordinator.awaitingReadBack, "the page is asked")
        box.held = "Typed in Markdown."
        hold.letGo()
        try await waitUntil("the page answers") { !coordinator.awaitingReadBack }
        #expect(box.held == "Typed in Markdown." && box.deliveries == 0)
        coordinator.setContent(box.held)
        try await waitUntil("the page has the newer text") { !coordinator.awaitingReadBack }
        #expect(await evaluate(webView, "window.editorAPI.getContent()") as? String == "Typed in Markdown.")
        _ = await runHeldTimers(webView)
    }

    /// Half of a pair of code units, which the host reads as a replacement
    /// character, is not typing the host has yet to take: a page holding one
    /// would never take a newer copy, however often it was asked.
    @Test func aPageHoldingHalfACharacterTakesANewerCopy() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let isHalf = await evaluate(webView, """
            (() => {
              const { view } = document.querySelector('.ProseMirror').editor;
              view.dispatch(view.state.tr.insertText('\\uD83D', 3));
              return !window.editorAPI.getContent().isWellFormed();
            })()
            """) as? Bool
        try #require(isHalf == true)
        try await flushed(coordinator)
        #expect(box.held.contains("\u{FFFD}"))
        var taken: Bool?
        coordinator.takeNewerCopy("Newer.") { taken = $0 }
        try await waitUntil("the page answers") { taken != nil }
        #expect(taken == true)
    }
}

/// An answer a page gives once the way out has given up on it is nobody's: a
/// keep then in its next pass is not settled by it. One that is only late is
/// wanted until something else is asked.
@MainActor
struct WritingPageAnswersTests {
    private final class Asked {
        var isWanted: () -> Bool = { false }
        var answer: (WritingPageAnswers.Answer) -> Bool = { _ in false }
        var limit: () -> Void = {}
    }

    private func ask(_ answers: WritingPageAnswers) async -> (Asked, Task<WritingPageAnswers.Answer, Never>) {
        let asked = Asked()
        answers.schedule = { asked.limit = $1 }
        let given = Task { @MainActor in
            await answers.wait { asked.isWanted = $0; asked.answer = $1 }
        }
        while !asked.isWanted() { await Task.yield() }
        return (asked, given)
    }

    @Test(.timeLimit(.minutes(1))) func anAnswerGivenUpOnIsNotWanted() async {
        let answers = WritingPageAnswers()
        let (asked, given) = await ask(answers)
        answers.giveUp()
        #expect(!asked.isWanted())
        #expect(!asked.answer(.shown))
        #expect(await given.value == .refused)
        #expect(await answers.wait { _ = $1($0() ? .shown : .refused) } == .shown)
    }

    @Test(.timeLimit(.minutes(1))) func aLateAnswerIsWantedUntilSomethingElseIsAsked() async {
        let answers = WritingPageAnswers()
        let (late, given) = await ask(answers)
        late.limit()
        #expect(await given.value == .unanswered)
        #expect(late.isWanted() && !late.answer(.shown))
        let (next, answered) = await ask(answers)
        #expect(!late.isWanted() && next.isWanted())
        #expect(next.answer(.shown))
        next.limit()
        #expect(await answered.value == .shown)
    }
}

/// Which of the texts an open document takes from its file are newer copies
/// from another device, and which are edits made here.
@MainActor
struct WorkspaceArrivalTests {
    private func adopted(
        _ f: ObservationFixture, pageMayHoldTyping: Bool = false
    ) throws -> [Bool] {
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in pageMayHoldTyping })
        f.editor.set(look.documents)
        #expect(look.adopted.isEmpty == pageMayHoldTyping)
        return look.adopted.map(\.arrived)
    }

    @Test func onlyAVersionThatCameInIsAnArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.write("The assistant's")
        #expect(try adopted(f) == [false])
        #expect(f.editor.all[0].arrivals == 0)
        try await f.install("The phone's")
        #expect(try adopted(f) == [true])
        #expect(f.editor.all[0].arrivals == 1)
        // One look has answered for it: the next edit here is an edit.
        try f.write("The assistant's again")
        #expect(try adopted(f) == [false])
        #expect(f.editor.all[0].arrivals == 1)
        _ = try await f.marks()
    }

    /// Edited here on top before anyone looked, it still came in: an Undo
    /// past both would go back past it.
    @Test func aVersionEditedSinceItCameInIsAnArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("The phone's")
        try f.write("The phone's, and the assistant's")
        #expect(try adopted(f) == [true])
        _ = try await f.marks()
    }

    /// The look that waits for the page takes nothing, and the one after its
    /// answer still knows the version came in.
    @Test func aLookThatWaitsForThePageKeepsTheArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("The phone's")
        #expect(try adopted(f, pageMayHoldTyping: true).isEmpty)
        #expect(try adopted(f) == [true])
        _ = try await f.marks()
    }

    /// Held as a conflict, it is still to be taken in: the writer's own
    /// typing undone, the look that takes it knows it came in.
    @Test func aVersionTakenAfterAConflictIsAnArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("The phone's")
        #expect(try adoptedNothing(f))
        #expect(f.editor.all[0].hasExternalConflict)
        f.editor.takeFromSurface("A", in: "outline.md")
        #expect(try adopted(f) == [true])
        #expect(f.editor.all[0].arrivals == 1)
        _ = try await f.marks()
    }

    /// Settled the writer's way, by saving over it or by typing the same
    /// words, it says nothing of the next text taken in.
    @Test(arguments: [false, true])
    func aVersionSettledIsNotTheNextTextsArrival(typedTheSame: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("The phone's")
        #expect(try adoptedNothing(f))
        if typedTheSame {
            f.editor.takeFromSurface("The phone's", in: "outline.md")
        } else {
            f.editor.takeSaved("The phone's", in: "outline.md")
            f.editor.takeFromSurface("The phone's", in: "outline.md")
        }
        #expect(try adoptedNothing(f))
        try f.write("The assistant's")
        #expect(try adopted(f) == [false])
        _ = try await f.marks()
    }

    /// The file's version, chosen, is a newer copy to the page.
    @Test func theFilesVersionChosenIsAnArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("The phone's")
        #expect(try adoptedNothing(f))
        f.editor.acceptExternal("outline.md")
        #expect(f.editor.all[0].text == "The phone's" && f.editor.all[0].arrivals == 1)
        _ = try await f.marks()
    }

    /// A file removed elsewhere leaves nothing to take in: one the assistant
    /// then writes in its place is an edit.
    @Test func aFileWrittenAgainAfterARemovalIsNotAnArrival() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("The phone's")
        _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
        #expect(try adoptedNothing(f))
        try f.write("The assistant's")
        #expect(try adopted(f) == [false])
        _ = try await f.marks()
    }

    private func adoptedNothing(_ f: ObservationFixture) throws -> Bool {
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        return look.adopted.isEmpty
    }
}
