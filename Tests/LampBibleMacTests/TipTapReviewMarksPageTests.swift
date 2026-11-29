import AppKit
import Foundation
import LampCore
import Testing
import WebKit
@testable import LampBibleMac

/// The writing page's review marks across an undo, driven in the bundled page
/// itself: a real WebKit view, the real coordinator, a real ⌘Z.
@MainActor
@Suite(.serialized)
struct TipTapReviewMarksPageTests {
    let text = "Alpha beta gamma.\n\nDelta epsilon zeta."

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

    func evaluate(_ webView: WKWebView, _ script: String) async -> Any? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in continuation.resume(returning: result) }
        }
    }

    func waitUntil(
        _ what: String, seconds: Double = 30, _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting until \(what)")
        throw CancellationError()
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
        try await Task.sleep(for: .milliseconds(100))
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
        try await Task.sleep(for: .milliseconds(100))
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
        let deadline = Date().addingTimeInterval(30)
        while !page.isReady, Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(page.isReady)
        coordinator.setContent("Alpha beta gamma.")

        func columnWidth(at size: Double) async throws -> Double {
            coordinator.setFontSize(size)
            try await Task.sleep(for: .milliseconds(150))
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
        let deadline = Date().addingTimeInterval(30)
        while !page.isReady, Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(page.isReady)
        let text = "Alpha beta gamma delta.\n\nEpsilon zeta eta theta."
        coordinator.setContent(text)
        try await Task.sleep(for: .milliseconds(200))
        // A point: a mark with nothing in it, after "gamma ".
        let marked = "Alpha beta gamma \(LampWritingReview.markStart)\(LampWritingReview.markEnd)delta.\n\nEpsilon zeta eta theta."
        coordinator.setReviewMarks(marked)
        try await Task.sleep(for: .milliseconds(300))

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
