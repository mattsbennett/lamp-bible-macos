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
    /// An edit made in the page itself, as typing makes one, which the page
    /// has not reported yet: it reports after a pause.
    private func typeInPage(_ webView: WKWebView) async {
        _ = await evaluate(webView, "window.editorAPI.insertHorizontalRule(); true")
    }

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
        coordinator.onContentChanged = { held = $0 }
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
        #expect(heldWhenAnswered != older)
    }

    /// A read is answered though the host let go of its editor as it asked,
    /// as a view torn down for the next document does.
    @Test func aReadIsAnsweredThoughItsEditorIsLetGoOf() async throws {
        var (coordinator, webView): (TipTapEditorCoordinator?, WKWebView) = try await editor()
        var held: String?
        coordinator?.onContentChanged = { held = $0 }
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

    /// With no page loaded there is nothing to read, and the step waiting on
    /// it goes ahead at once.
    @Test func aReadWithNoPageAnswersAtOnce() {
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        var answered = false
        coordinator.flush { answered = true }
        #expect(answered)
    }
}
