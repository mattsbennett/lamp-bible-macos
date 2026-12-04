import Foundation
import Testing
import WebKit
@testable import LampBibleMac

/// Text the host takes in over a document that looked clean once its page
/// was read, such as a file changed on disk, goes into the page only if the
/// page holds no typing since that read (`replaceIfUnchanged`). Typed after
/// the read, a keystroke is not reported yet, and pushing the new text over
/// it lost it. In the review-marks suite, which is serialized, so no two
/// pages run side by side.
extension TipTapReviewMarksPageTests {
    private static let fromDisk = "Alpha beta gamma, as the assistant left it.\n\nDelta epsilon zeta."

    /// The page, its document's text, and every text delivered to it.
    private func readEditor() async throws -> (TipTapEditorCoordinator, WKWebView, ReplaceBox) {
        let (coordinator, webView) = try await editor()
        let box = ReplaceBox(text)
        coordinator.onContentChanged = { box.held = $0; box.deliveries.append($0) }
        coordinator.currentText = { box.held }
        var answered = false
        coordinator.flush { answered = true }
        try await waitUntil("the page is read") { answered }
        return (coordinator, webView, box)
    }

    final class ReplaceBox {
        var held: String
        var deliveries: [String] = []
        init(_ held: String) { self.held = held }
    }

    private func replace(_ coordinator: TipTapEditorCoordinator, _ markdown: String) async throws -> Bool {
        var answer: Bool?
        coordinator.replaceIfUnchanged(markdown) { answer = $0 }
        try await waitUntil("the replace is answered") { answer != nil }
        return try #require(answer)
    }

    /// Typed into after its read: the page keeps its text, the typing goes
    /// to the document, and the host is told to hold its text beside it.
    @Test func aPageTypedIntoSinceItsReadKeepsItsText() async throws {
        let (coordinator, webView, box) = try await readEditor()
        defer { coordinator.detach() }
        _ = await evaluate(webView, "window.editorAPI.insertHorizontalRule(); true")
        // The host takes the file in, as the look at the disk does.
        box.held = Self.fromDisk
        let replaced = try await replace(coordinator, Self.fromDisk)
        #expect(!replaced)
        let onPage = await evaluate(webView, "window.editorAPI.getContent()") as? String
        #expect(onPage?.contains("---") == true, "the typing is still on the page: \(onPage ?? "nil")")
        #expect(onPage?.contains("assistant") == false)
        #expect(box.held.contains("---"), "the typing reached the document: \(box.held)")
        #expect(coordinator.lastKnownMarkdown == box.held)
    }

    /// Untouched, with its last read given up on: the page is compared with
    /// its text as loaded, so the file's text goes in rather than a conflict
    /// nobody needs, whose holding back of saves could lose what is typed
    /// next.
    @Test func anUntouchedPageWhoseReadWasGivenUpOnTakesTheText() async throws {
        let (coordinator, webView, box) = try await readEditor()
        defer { coordinator.detach() }
        // A read given up on before its answer, as a stalled page's is.
        await markNextRead(webView)
        var answered = false
        givingUpAtOnce { coordinator.flush { answered = true } }
        #expect(answered)
        await pageHasAnswered(webView)
        box.held = Self.fromDisk
        let replaced = try await replace(coordinator, Self.fromDisk)
        #expect(replaced)
        let onPage = await evaluate(webView, "window.editorAPI.getContent()") as? String
        #expect(onPage?.contains("as the assistant left it") == true, "\(onPage ?? "nil")")
        #expect(box.deliveries.isEmpty, "\(box.deliveries)")
    }

    /// Untouched since its read: the text goes in, and nothing comes back
    /// to the document.
    @Test func aPageAsItWasReadTakesTheText() async throws {
        let (coordinator, webView, box) = try await readEditor()
        defer { coordinator.detach() }
        box.held = Self.fromDisk
        let replaced = try await replace(coordinator, Self.fromDisk)
        #expect(replaced)
        let onPage = await evaluate(webView, "window.editorAPI.getContent()") as? String
        #expect(onPage?.contains("as the assistant left it") == true, "\(onPage ?? "nil")")
        #expect(box.deliveries.isEmpty, "\(box.deliveries)")
        #expect(coordinator.lastKnownMarkdown == Self.fromDisk)
    }

    /// Let go of while the replace is in flight: the answer's text is that
    /// page's, which its release read hands over if anything does. Delivered
    /// late, it could go over a document reopened since and typed into. Keyless
    /// here, so no release read delivers either, and any delivery is the
    /// answer's.
    @Test func aRefusalFromAPageLetGoDeliversNothing() async throws {
        let (coordinator, webView, box) = try await readEditor()
        // The typing's own report held until the editor has let go: sent
        // 300 ms after the typing, it reached a loaded machine's editor
        // before the let-go, once, and was rightly delivered.
        await holdTimers(webView)
        _ = await evaluate(webView, "window.editorAPI.insertHorizontalRule(); true")
        box.held = Self.fromDisk
        var answer: Bool?
        coordinator.replaceIfUnchanged(Self.fromDisk) { answer = $0 }
        coordinator.detach()
        try await waitUntil("the replace is answered") { answer != nil }
        // The report goes out now, to a page no editor holds.
        await runHeldTimers(webView)
        #expect(answer == false)
        #expect(box.deliveries.isEmpty, "\(box.deliveries)")
        #expect(box.held == Self.fromDisk)
    }

    /// With no page loaded there is nothing to hold typing, and the host's
    /// text goes in as any other.
    @Test func aReplaceWithNoPageGoesAheadAtOnce() {
        let coordinator = TipTapEditorCoordinator(mediaScopeID: "page-test")
        var answer: Bool?
        coordinator.replaceIfUnchanged(Self.fromDisk) { answer = $0 }
        #expect(answer == true)
    }
}
