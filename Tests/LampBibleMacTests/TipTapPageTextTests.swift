import Foundation
import Testing
import WebKit
@testable import LampBibleMac

/// The page's text reaching the host by one road
/// (`lamp-bible-core/Documentation/PageTextHandOffPlan.md`, item 1): a
/// report or a read's answer goes to the binding the page was made with, in
/// the turn the coordinator learns it. In the review-marks suite, which is
/// serialized, so no two pages run side by side.
extension TipTapReviewMarksPageTests {
    /// Supply the load's read-back and the answer at quit separately.
    /// A failed script can leave a readable empty or partial document.
    private final class OpeningPage: WKWebView {
        var baseline: String?
        var remainingText = ""
        var attempts = 0
        override func reload() -> WKNavigation? { nil }
        override func evaluateJavaScript(
            _ script: String, completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil
        ) {
            if script.contains("editorAPI.load(") {
                attempts += 1
                completionHandler?(baseline, nil)
            } else {
                completionHandler?(script.contains("editorAPI.getContent()") ? remainingText : nil, nil)
            }
        }
    }

    @Test(arguments: ["", "Alpha"])
    func aFailedOpeningCannotReplaceTheWritingOnQuit(remaining: String) {
        let page = OpeningPage()
        page.remainingText = remaining
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "writing")
        coordinator.documentKey = "writing/#writing"
        coordinator.webView = page
        var failures = 0
        coordinator.onLoadFailure = { failures += 1 }
        var held = text
        coordinator.currentText = { held }
        coordinator.onContentChanged = { held = $0 }
        coordinator.setContent(text)
        coordinator.becomeReady()
        coordinator.becomeReady()
        #expect(page.attempts == 2)
        #expect(failures == 1)
        var answered = false
        coordinator.flush { answered = true }
        #expect(answered)
        #expect(held == text)
        #expect(!coordinator.hasLoadedContent)
    }

    @Test func anUntouchedReadBackIsOnlyABaselineButAnActualDeletionStillSaves() {
        let page = OpeningPage()
        page.baseline = "Alpha"
        page.remainingText = "Alpha"
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "writing")
        coordinator.webView = page
        var held = text
        coordinator.currentText = { held }
        coordinator.onContentChanged = { held = $0 }
        coordinator.setContent(text)
        coordinator.becomeReady()
        coordinator.flush {}
        #expect(held == text)
        page.remainingText = ""
        coordinator.flush {}
        #expect(held.isEmpty)
    }

    /// An edit made in the page itself, as typing makes one, which the page
    /// has not reported yet: it reports after a pause.
    private func typeInPage(_ webView: WKWebView) async {
        _ = await evaluate(webView, "window.editorAPI.insertHorizontalRule(); true")
    }

    /// Marks the page's next read, so its answer can be told from the page's
    /// own report of the same typing.
    func markNextRead(_ webView: WKWebView) async {
        _ = await evaluate(webView, """
            (() => {
              const read = window.editorAPI.getContent;
              window.editorAPI.getContent = function () {
                window.editorAPI.getContent = read;
                return read() + \(String(reflecting: "\n\n" + Self.lateMark));
              };
              return true;
            })()
            """)
    }

    /// Runs `body`, then ends every wait it began at once, in the same turn
    /// of the main queue: before any answer from the page, which always comes
    /// on a later turn. The order of a give-up and an answer is then fixed,
    /// not a race against a timer.
    func givingUpAtOnce(_ body: () -> Void) {
        for giveUp in holdingGiveUps(body) { giveUp() }
    }

    /// Runs `body`, holding every give-up of a wait it begins, and returns
    /// them for the test to run when it chooses: a read it begins is then
    /// answered however long a loaded machine takes, not given up on after
    /// `PageReleaseReads.patience` (2 s), which a full run can reach.
    func holdingGiveUps(_ body: () -> Void) -> [() -> Void] {
        let reads = PageReleaseReads.shared
        let schedule = reads.schedule
        var held: [() -> Void] = []
        reads.schedule = { _, action in held.append(action) }
        body()
        reads.schedule = schedule
        return held
    }

    /// Returns once the page has answered every script sent before it: a
    /// page answers in order.
    func pageHasAnswered(_ webView: WKWebView) async {
        _ = await evaluate(webView, "true")
    }

    static let lateMark = "Answered late."

    private func flushed(_ coordinator: TipTapEditorCoordinator) async throws {
        var answered = false
        coordinator.flush { answered = true }
        try await waitUntil("the read is answered") { answered }
    }

    /// The writer typed, paused, and typed again: the page's report of the
    /// first typing reaches the host just before a read of all of it. The
    /// read's text is delivered. A host that took a read only if its copy
    /// hadn't moved since it asked lost the second typing.
    @Test func aReadReachesTheDocumentThoughAnOlderReportLandsFirst() async throws {
        let (coordinator, webView) = try await editor()
        defer { coordinator.detach() }
        var held = text
        var deliveries: [String] = []
        coordinator.onContentChanged = { held = $0; deliveries.append($0) }
        coordinator.currentText = { held }
        let older = "Alpha beta gamma.\n\nDelta epsilon zeta, then more."
        // More typing, and the page's report of the earlier typing set to go
        // out from inside the read: after the host asked, before its answer,
        // as a debounced report can.
        _ = await evaluate(webView, """
            (() => {
              const read = window.editorAPI.getContent;
              window.editorAPI.getContent = function () {
                window.editorAPI.getContent = read;
                window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'contentChanged', markdown: \(String(reflecting: older)) });
                return read();
              };
              window.editorAPI.insertHorizontalRule();
              return true;
            })()
            """)
        var heldWhenAnswered: String?
        coordinator.flush { heldWhenAnswered = held }
        try await waitUntil("the read is answered") { heldWhenAnswered != nil }
        let onPage = await evaluate(webView, "window.editorAPI.getContent()") as? String
        #expect(heldWhenAnswered == onPage, "the document holds what the page holds")
        // The report did land first, as WebKit orders a page's messages
        // before a later script's answer: the case this is about. On a busy
        // machine the page's own report of the typing can come in ahead of
        // both, so the order is what is held, not the count.
        let olderAt = deliveries.firstIndex(of: older)
        #expect(olderAt != nil && deliveries.last == onPage && olderAt! < deliveries.count - 1, "\(deliveries)")
    }

    /// The page's text reaches the host as a native Swift string, not one
    /// bridged from WebKit's UTF-16 `NSString`: SwiftUI compares the
    /// writing's text many times a view update, and a bridged one made each
    /// comparison a walk through Core Foundation with normalization, which
    /// held the main thread as typing resumed after a pause.
    @Test func thePagesTextReachesTheHostNative() async throws {
        let start = "Caf\u{E9} \u{201C}quoted\u{201D} \u{2014} and more."
        let (coordinator, webView) = try await editor(start)
        defer { coordinator.detach() }
        var held: String?
        coordinator.onContentChanged = { held = $0 }
        coordinator.currentText = { held ?? start }
        await typeInPage(webView)
        try await flushed(coordinator)
        let delivered = try #require(held)
        #expect(delivered.contains("\u{201C}quoted\u{201D}"))
        #expect(delivered.isContiguousUTF8, "the delivered text is native")
    }

    /// The copy is the same text, scalar for scalar, as reading the bridged
    /// string gives: a lone surrogate, which a page can hold, reads as
    /// U+FFFD either way.
    @Test func aNativeCopyIsTheSameText() {
        let units: [UInt16] = Array("Caf\u{E9} \u{201C}q\u{201D} \u{1F642} ".utf16) + [0xD800] + Array(" end".utf16)
        let bridged = units.withUnsafeBufferPointer {
            NSString(characters: $0.baseAddress!, length: $0.count)
        } as String
        #expect(!bridged.isContiguousUTF8, "the case under test is a bridged string")
        let native = TipTapEditorCoordinator.nativeText(bridged)
        #expect(native.isContiguousUTF8)
        #expect(Array(native.unicodeScalars) == Array(bridged.unicodeScalars))
        #expect(native.unicodeScalars.contains("\u{FFFD}"))
        #expect(TipTapEditorCoordinator.nativeText("") == "")
    }

    /// A read is answered though the host let go of its editor as it asked,
    /// as a view torn down for the next document does.
    @Test func aReadIsAnsweredThoughItsEditorIsLetGoOf() async throws {
        var (coordinator, webView): (TipTapEditorCoordinator?, WKWebView) = try await editor()
        var held: String?
        coordinator?.onContentChanged = { held = $0 }
        let start = text
        coordinator?.currentText = { held ?? start }
        await typeInPage(webView)
        weak var weakCoordinator = coordinator
        var answered = false
        coordinator?.flush { answered = true }
        coordinator = nil
        try await waitUntil("the read is answered") { answered }
        #expect(held?.contains("---") == true, "the typing reached the document")
        weakCoordinator?.detach()
    }

    /// What the coordinator knows the host holds is what it gave the host:
    /// a read whose text the host never took left the coordinator thinking
    /// the host held it, and the host's older copy then went back into the
    /// page as though new.
    @Test func whatTheCoordinatorKnowsIsWhatItDelivered() async throws {
        let (coordinator, webView) = try await editor()
        defer { coordinator.detach() }
        var held = text
        coordinator.onContentChanged = { held = $0 }
        coordinator.currentText = { held }
        await typeInPage(webView)
        try await flushed(coordinator)
        #expect(held != text, "the typing reached the document")
        #expect(coordinator.lastKnownMarkdown == held)
    }

    /// A document only looked at is not rewritten in the page's own spelling
    /// of its Markdown (`*` lists as `-`).
    @Test func aDocumentOnlyLookedAtIsNotDelivered() async throws {
        let (coordinator, _) = try await editor("* one\n* two\n\nAfter the list.")
        defer { coordinator.detach() }
        var delivered: String?
        coordinator.onContentChanged = { delivered = $0 }
        try await flushed(coordinator)
        #expect(delivered == nil, "delivered \(String(describing: delivered))")
    }

    // MARK: Media links (item 5c)

    /// A coordinator on a fresh page showing `markdown` with its pictures,
    /// set up as the writing editor's host sets one up: `abc` is a rich
    /// media ID, and the media map points it, and the legacy `old.png`, at
    /// a picture in the document's media folder. Ready, delivering to `held`.
    private func mediaEditor(_ markdown: String) async throws
        -> (TipTapEditorCoordinator, WKWebView, Box) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Media/Devotionals/page-test", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // One transparent pixel.
        let pixel = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
        let picture = folder.appendingPathComponent("pic.png")
        try pixel.write(to: picture)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test", richMediaIDs: ["abc"])
        coordinator.attach(page)
        try await waitUntil("the page is ready") { page.isReady }
        coordinator.setMediaMap([
            "abc": picture.absoluteString,
            "pic.png": picture.absoluteString,
            "old.png": picture.absoluteString,
        ])
        coordinator.setContent(markdown)
        try await waitUntil("the text is on the page") { coordinator.hasLoadedContent }
        let box = Box(markdown)
        coordinator.documentKey = "doc-\(UUID().uuidString)"
        coordinator.onContentChanged = { box.held = $0; box.deliveries += 1; box.delivered.append($0) }
        coordinator.currentText = { box.held }
        return (coordinator, page.webView, box)
    }

    /// A document only looked at is not rewritten when its media list
    /// changes while it is open, as a sync dropping a picture's ID does. The
    /// page's text is the same; made portable against the new list it reads
    /// differently, and was delivered as an edit.
    @Test func aDocumentOnlyLookedAtIsNotDeliveredThoughItsMediaListChanged() async throws {
        let markdown = "Before the picture.\n\n![Pic](media/abc)\n\nAfter it."
        let (coordinator, webView, box) = try await mediaEditor(markdown)
        defer { coordinator.detach() }
        let shown = await evaluate(webView, "document.querySelector('.ProseMirror img')?.getAttribute('src') ?? ''") as? String
        #expect(shown?.hasPrefix("file:") == true, "the page shows the picture from the map: \(String(describing: shown))")
        let before = await evaluate(webView, "window.editorAPI.getContent()") as? String
        coordinator.updateRichMediaIDs([])
        coordinator.setMediaMap(["pic.png": "file:///nowhere/pic.png"])
        let after = await evaluate(webView, "window.editorAPI.getContent()") as? String
        #expect(before == after, "the page's own spelling moved with its media map")
        try await flushed(coordinator)
        #expect(box.deliveries == 0, "delivered \(box.held)")
        #expect(box.held == markdown)
    }

    /// An edit to a document with pictures reaches it with its links
    /// portable: a rich ID as `media/id`, a legacy file under its scope.
    @Test func anEditDeliversMediaLinksPortable() async throws {
        let markdown = "![Pic](media/abc)\n\n![Old](lamp-media://page-test/old.png)\n\nAfter them."
        let (coordinator, webView, box) = try await mediaEditor(markdown)
        defer { coordinator.detach() }
        await typeInPage(webView)
        try await flushed(coordinator)
        #expect(box.deliveries == 1)
        #expect(box.held.contains("---"), "the typing reached the document")
        #expect(box.held.contains("](media/abc)"), "\(box.held)")
        #expect(box.held.contains("](lamp-media://page-test/old.png)"), "\(box.held)")
    }

    /// With no page loaded there is nothing to read, and the step waiting on
    /// it goes ahead at once.
    @Test func aReadWithNoPageAnswersAtOnce() {
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        var answered = false
        coordinator.flush { answered = true }
        #expect(answered)
    }

    // MARK: Letting go reads (item 2)

    /// A coordinator on `editor()`'s page that delivers to `held`, as the
    /// writing editor's does, keyed by `key`.
    private func keyedEditor(_ key: String?, _ markdown: String? = nil) async throws
        -> (TipTapEditorCoordinator, WKWebView, Box) {
        let (coordinator, webView) = try await editor(markdown)
        let box = Box(markdown ?? text)
        coordinator.documentKey = key
        coordinator.onContentChanged = { box.held = $0; box.deliveries += 1; box.delivered.append($0) }
        coordinator.currentText = { box.held }
        return (coordinator, webView, box)
    }

    final class Box {
        var held: String
        var deliveries = 0
        /// Every text delivered, in order: a later one can cover an earlier.
        var delivered: [String] = []
        init(_ held: String) { self.held = held }
    }

    /// What was typed since the page's last report reaches the document as
    /// the page is let go, as it is when the writer moves to another tab.
    @Test func textNotYetReportedIsDeliveredAsThePageIsLetGo() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key)
        // The typing's own report held, so only the let-go's read can bring
        // it, however long a loaded machine takes to get to the let-go.
        await holdTimers(webView)
        await typeInPage(webView)
        // And the read waited for until it answers: given up on after the
        // usual two seconds, which a full run once reached, it brought
        // nothing, rightly, and the test waited out its time limit.
        let giveUps = holdingGiveUps { coordinator.detach() }
        #expect(PageReleaseReads.shared.isOwed(key), "the read is owed until answered")
        try await waitUntil("the read is answered") { !PageReleaseReads.shared.isOwed(key) }
        #expect(box.held.contains("---"), "the typing reached the document")
        // Late, the give-ups settle nothing, and the page's timers are its
        // own again.
        for giveUp in giveUps { giveUp() }
        await runHeldTimers(webView)
        #expect(box.held.contains("---") && box.deliveries == 1, "\(box.delivered)")
    }

    /// The same for a page the pool won't keep, torn down once it answered.
    @Test func aPageThePoolWontKeepIsStillRead() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key)
        await typeInPage(webView)
        coordinator.page?.markUnfitForReuse()
        coordinator.detach()
        try await waitUntil("the typing reaches the document") { box.held.contains("---") }
    }

    /// The page is read, then left empty for whichever document the pool
    /// hands it to next.
    @Test func aPageLetGoIsReadThenLeftEmpty() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key)
        await typeInPage(webView)
        coordinator.detach()
        try await waitUntil("the read is answered") { !PageReleaseReads.shared.isOwed(key) }
        #expect(box.held.contains("---"))
        try await waitUntil("the page is empty") {
            await self.evaluate(webView, "window.editorAPI.getContent()") as? String == ""
        }
    }

    /// A document only looked at delivers nothing as its page is let go.
    @Test func aPageOnlyLookedAtDeliversNothingAsItIsLetGo() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, _, box) = try await keyedEditor(key, "* one\n* two\n\nAfter the list.")
        coordinator.detach()
        try await waitUntil("the read is answered") { !PageReleaseReads.shared.isOwed(key) }
        #expect(box.deliveries == 0)
    }

    /// The document's next page, ready at once from the pool, waits for its
    /// last page's read and loads what that brought, once, on a fresh
    /// history: an Undo there takes nothing back.
    @Test func aDocumentsNextPageWaitsForItsLastPagesText() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (first, webView, box) = try await keyedEditor(key)
        await typeInPage(webView)
        // The next page, loaded and waiting, as the pool keeps one.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        try await waitUntil("the next page is ready") { page.isReady }
        let next = TipTapEditorCoordinator(mediaScopeID: "page-test")
        defer { next.detach() }
        next.documentKey = key
        next.currentText = { box.held }
        var nextDeliveries = 0
        next.onContentChanged = { box.held = $0; nextDeliveries += 1 }
        // The host is told the page is ready only once its text has gone in:
        // a command before then would be lost when the text did.
        var readies: [Bool] = []
        next.onReady = { readies.append(PageReleaseReads.shared.isOwed(key)) }
        next.setContent(box.held)
        first.detach()
        next.attach(page)
        try await waitUntil("the next page shows the typing") {
            guard next.hasLoadedContent else { return false }
            let onPage = await self.evaluate(page.webView, "window.editorAPI.getContent()") as? String
            return onPage?.contains("---") == true
        }
        let shown = await evaluate(page.webView, "window.editorAPI.getContent()") as? String
        await holdTimers(page.webView)
        _ = await evaluate(page.webView, """
            (() => { const target = document.querySelector('.ProseMirror'); target.focus();
              target.dispatchEvent(new KeyboardEvent('keydown', { key: 'z', code: 'KeyZ', keyCode: 90, metaKey: true, bubbles: true, cancelable: true }));
              return true; })()
            """)
        // Any report the Undo set going is out before the count is read.
        await runHeldTimers(page.webView)
        #expect(await evaluate(page.webView, "window.editorAPI.getContent()") as? String == shown,
                "nothing to undo: the text was loaded once")
        #expect(nextDeliveries == 0)
        #expect(readies == [false], "ready reported while the read was owed: \(readies)")
    }

    /// A keyed editor reports ready only once its text is on the page and
    /// read back, once. Before then a formatting command waits behind the
    /// load, and a page let go in that time is not read, so the command
    /// would be lost.
    @Test func aKeyedEditorReportsReadyOnlyOnceItsTextIsLoaded() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        try await waitUntil("the page is ready") { page.isReady }
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        defer { coordinator.detach() }
        coordinator.documentKey = "doc-\(UUID().uuidString)"
        coordinator.currentText = { self.text }
        var loadedWhenReady: [Bool] = []
        coordinator.onReady = { loadedWhenReady.append(coordinator.hasLoadedContent) }
        // As the host makes one: its text first, then the page.
        coordinator.setContent(text)
        coordinator.attach(page)
        try await waitUntil("the editor reports ready") { !loadedWhenReady.isEmpty }
        // Whatever the page had posted is in before the count is read.
        await pageHasAnswered(page.webView)
        #expect(loadedWhenReady == [true], "\(loadedWhenReady)")
    }

    /// A keyed editor's host, which listens for the selection only once the
    /// editor is ready, still learns the one the page reported as it loaded
    /// the text: a document opening on a heading shows Heading 1, not body
    /// text, before the caret moves.
    @Test func aKeyedEditorsHostLearnsTheSelectionTheTextOpenedOn() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-page-\(UUID().uuidString)", isDirectory: true)
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        try await waitUntil("the page is ready") { page.isReady }
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        defer { coordinator.detach() }
        let markdown = "# A Heading\n\nThen body text."
        coordinator.documentKey = "doc-\(UUID().uuidString)"
        coordinator.currentText = { markdown }
        var selections: [TipTapSelectionState] = []
        // As the writing editor's host does: the selection is listened for
        // from ready on.
        coordinator.onReady = {
            coordinator.onSelectionChanged = { selections.append($0) }
        }
        coordinator.setContent(markdown)
        coordinator.attach(page)
        try await waitUntil("the host learns the selection") { !selections.isEmpty }
        await pageHasAnswered(page.webView)
        #expect(selections.map(\.heading) == [1], "\(selections)")
    }

    /// A document the host replaced itself after its page was let go — a
    /// file changed on disk, adopted — is not overwritten by that page's late
    /// read, which is about the page before it.
    @Test func aDocumentTheHostReplacedIsNotOverwrittenByALateRead() async throws {
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key)
        await typeInPage(webView)
        coordinator.detach()
        box.held = "Changed on disk."
        try await waitUntil("the read is answered") { !PageReleaseReads.shared.isOwed(key) }
        #expect(box.held == "Changed on disk.")
    }

    /// A restore the page made, which the document didn't take — the writer
    /// had moved on before it answered — reaches the document by the next
    /// read. The page knowing the text is not the document holding it.
    @Test func aRestoreTheDocumentDidntTakeReachesItByTheNextRead() async throws {
        let (coordinator, _, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let restored = "Alpha beta gamma.\n\nDelta eta zeta."
        var answer: TipTapRestore?
        coordinator.restoreWording(restored, expected: text) { answer = $0 }
        try await waitUntil("the page answers") { answer != nil }
        try await flushed(coordinator)
        #expect(box.held == restored)
    }

    // MARK: A push closes the road (item 3)

    /// A report the page posted before the host's text replaced its own
    /// arrives after the host sent that text: it is about the text replaced,
    /// and is not taken for an edit of the new one.
    @Test func aReportFromBeforeTheHostsTextIsNotTakenForAnEdit() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let stale = "Alpha beta gamma.\n\nDelta epsilon zeta, typed before."
        let fromHost = "Written in the Markdown view."
        // Posted by the page now, read by the host only after this turn.
        webView.evaluateJavaScript("""
            window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'contentChanged', markdown: \(String(reflecting: stale)) }); true
            """, completionHandler: nil)
        box.held = fromHost
        coordinator.setContent(fromHost)
        try await waitUntil("the host's text is on the page") {
            await self.evaluate(webView, "window.editorAPI.getContent()") as? String == fromHost
        }
        // The stale report was posted before that read's answer, so it is
        // in: a page's messages arrive before a later script's answer.
        #expect(box.held == fromHost)
        #expect(box.deliveries == 0)
        #expect(coordinator.lastKnownMarkdown == fromHost)
    }

    /// A release read given up on delivers nothing when it does answer: the
    /// document's next page has loaded without it by then, and may hold
    /// typing it would replace. The page is torn down, not kept waiting.
    @Test func aReleaseReadGivenUpOnDeliversNothing() async throws {
        let reads = PageReleaseReads.shared
        let key = "doc-\(UUID().uuidString)"
        let (coordinator, webView, box) = try await keyedEditor(key)
        await typeInPage(webView)
        await markNextRead(webView)
        givingUpAtOnce { coordinator.detach() }
        await pageHasAnswered(webView)
        #expect(!reads.isOwed(key))
        #expect(!box.delivered.contains { $0.contains(Self.lateMark) }, "a late answer was delivered: \(box.delivered)")
    }

    /// A read of the page in front given up on lets its step go ahead, once,
    /// and its late answer delivers nothing: a page made since may hold
    /// typing it would replace.
    @Test func aReadGivenUpOnGoesAheadOnceAndDeliversNothing() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        await typeInPage(webView)
        await markNextRead(webView)
        var steps = 0
        givingUpAtOnce { coordinator.flush { steps += 1 } }
        await pageHasAnswered(webView)
        #expect(steps == 1)
        #expect(!box.delivered.contains { $0.contains(Self.lateMark) }, "a late answer was delivered: \(box.delivered)")
    }

    /// A report from a page the host hasn't yet given its newer text —
    /// typed in the Markdown view while the page sat hidden — is not taken
    /// over that text: the page gets it on the next update.
    @Test func aReportIsNotTakenOverTextThePageHasntSeen() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let typedInMarkdown = "Typed in the Markdown view."
        box.held = typedInMarkdown
        _ = await evaluate(webView, """
            window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'contentChanged', markdown: 'An older report.' }); true
            """)
        // The report was posted before that script's answer, so it is in.
        #expect(box.held == typedInMarkdown)
        #expect(box.deliveries == 0)
    }

    /// An Undo back to text the document held a moment ago is an edit like
    /// any other: after a restore, ⌘Z before the page's report.
    @Test func anUndoBackToEarlierTextReachesTheDocument() async throws {
        let (coordinator, webView, box) = try await keyedEditor("doc-\(UUID().uuidString)")
        defer { coordinator.detach() }
        let restored = "Alpha beta gamma.\n\nDelta eta zeta."
        var answer: TipTapRestore?
        coordinator.restoreWording(restored, expected: text) { answer = $0 }
        try await waitUntil("the page answers") { answer != nil }
        box.held = restored  // the host takes the restore, as it does
        _ = await evaluate(webView, """
            (() => { const target = document.querySelector('.ProseMirror'); target.focus();
              target.dispatchEvent(new KeyboardEvent('keydown', { key: 'z', code: 'KeyZ', keyCode: 90, metaKey: true, bubbles: true, cancelable: true }));
              return true; })()
            """)
        try await flushed(coordinator)
        #expect(box.held == text, "the undo reached the document")
    }

    /// An editor with no key is let go as before: nothing is read from its
    /// page, whose binding may already be another document's.
    @Test func aKeylessEditorIsLetGoAsBefore() async throws {
        let (coordinator, webView, box) = try await keyedEditor(nil)
        // The typing's own report waits on the page's timers, held here so
        // it can't go out while the editor still holds the page, however
        // long a loaded machine takes to get to the let-go (it did, once, and
        // was rightly delivered).
        await holdTimers(webView)
        await typeInPage(webView)
        let typed = try #require(await evaluate(webView, "window.editorAPI.getContent()") as? String)
        coordinator.detach()
        // Whatever the pool's emptying of the page left of that pause runs
        // now, after the let-go, and the page's timers are its own again.
        await runHeldTimers(webView)
        // And the typing's report, arriving after the editor let go of the
        // page, as a report already posted can.
        _ = await evaluate(webView, """
            window.webkit.messageHandlers.tiptapBridge.postMessage({ type: 'contentChanged', markdown: \(String(reflecting: typed)) }); true
            """)
        #expect(box.deliveries == 0)
    }
}

/// What a page being let go owes its document, apart from any page.
@MainActor
struct PageReleaseReadsTests {
    @Test func aWaitRunsOnceTheLastReadIsIn() {
        let reads = PageReleaseReads()
        let first = reads.begin("a")
        let second = reads.begin("a")
        var ran = 0
        reads.whenSettled("a") { ran += 1 }
        reads.whenSettled("b") { ran += 10 }
        #expect(ran == 10, "nothing owed for b: at once")
        reads.end("a", first)
        #expect(ran == 10 && reads.isOwed("a"))
        reads.end("a", second)
        #expect(ran == 11 && !reads.isOwed("a"))
        reads.end("a", second)
        #expect(ran == 11, "an end with nothing owed runs nothing again")
    }

    /// A read that never answers is owed no more after a while: the page
    /// waiting on it goes ahead, and the document's later pages don't wait
    /// on it too. Its late answer settles no newer read.
    @Test func aReadThatNeverAnswersIsOwedNoMore() {
        let reads = PageReleaseReads()
        var giveUps: [() -> Void] = []
        reads.schedule = { _, action in giveUps.append(action) }
        let lost = reads.begin("a")
        var ran = 0
        reads.whenSettled("a") { ran += 1 }
        #expect(ran == 0)
        giveUps.removeFirst()()
        #expect(ran == 1)
        #expect(!reads.isOwed("a"), "later pages don't wait on it")
        _ = reads.begin("a")
        reads.end("a", lost)
        #expect(reads.isOwed("a"), "its late answer settles no newer read")
    }

    /// One editor's steps wait on all of its pages being let go, and on no
    /// other editor's.
    @Test func anEditorWaitsOnItsOwnPagesOnly() {
        let reads = PageReleaseReads()
        let draft = reads.begin("w1/draft.md")
        let outline = reads.begin("w1/outline")
        let other = reads.begin("w2/draft.md")
        var ran = 0
        reads.whenSettled(scope: "w1") { ran += 1 }
        reads.whenSettled(scope: "w3") { ran += 10 }
        #expect(ran == 10, "nothing owed under w3: at once")
        reads.end("w1/draft.md", draft)
        #expect(ran == 10, "w1's outline is still owed")
        reads.end("w1/outline", outline)
        #expect(ran == 11)
        #expect(reads.isOwed(scope: "w2") && !reads.isOwed(scope: "w"), "a scope is a whole part of the key")
        reads.end("w2/draft.md", other)
        #expect(ran == 11)
    }
}
