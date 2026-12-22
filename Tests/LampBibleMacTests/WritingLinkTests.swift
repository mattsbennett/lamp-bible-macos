import AppKit
import SwiftUI
import Testing
import WebKit
import LampCore
import LampModuleKit
@testable import LampBibleMac
import LampBibleMacSupport

extension TipTapReviewMarksPageTests {
    /// A window that says it was brought forward, never becoming key.
    private final class ToldWindow: NSWindow {
        var broughtForward = 0
        override func makeKeyAndOrderFront(_ sender: Any?) { broughtForward += 1 }
    }

    /// An editor of `id` in a window of its own.
    private func withEditor(of id: String, _ body: (ToldWindow) async throws -> Void) async throws {
        let window = ToldWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 100, height: 100),
                                styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let visibility = PaneVisibility(), token = UUID()
        window.contentView = NSHostingView(rootView: Color.clear.reportsVisibility(to: visibility))
        window.contentView?.layoutSubtreeIfNeeded()
        OpenWritingEditors.register(visibility, writingID: id, token: token)
        defer {
            OpenWritingEditors.unregister(writingID: id, token: token)
            window.contentView = nil
            window.close()
        }
        try await body(window)
    }

    /// What `follow` asked to open.
    private func opened(_ links: [String]) -> [String] {
        let before = WritingLink.open
        defer { WritingLink.open = before }
        var asked: [String] = []
        WritingLink.open = { asked.append($0.absoluteString) }
        for link in links { WritingLink.follow(URL(string: link)!) }
        return asked
    }

    @Test func aLinkToAnOpenWritingBringsItsWindowForward() async throws {
        let id = "linked-\(UUID().uuidString)", link = LampMacLink.writing(id).url.absoluteString
        #expect(!OpenWritingEditors.bringForward(id))
        #expect(opened([link]) == [link])
        try await withEditor(of: id) { window in
            #expect(opened([link]).isEmpty)
            #expect(window.broughtForward == 1)
            #expect(opened(["lampbible://writing/another"]) == ["lampbible://writing/another"])
            #expect(window.broughtForward == 1)
        }
    }

    @Test func aLinkOpensNoFileAndNoScript() {
        let web = ["https://example.com/a", "mailto:someone@example.com"]
        #expect(opened(web + ["file:///Applications/Calculator.app", "javascript:alert(1)"]) == web)
    }

    @Test func anInstalledWritingOfTheSameIDIsReadHere() async throws {
        let id = "twin-\(UUID().uuidString)"
        let writings = ["installed", "mine"].map {
            LampDevotional(id: id, moduleID: $0, moduleName: $0, title: "Morning", content: $0, isEditable: $0 == "mine")
        }
        func isShown(_ module: String?) -> Bool {
            LibraryRootView.isShownElsewhere(
                WritingDestination(id: LampExactID(id), module: module.map { LampExactID($0) }), in: writings
            )
        }
        #expect(!isShown("mine"))
        try await withEditor(of: id) { _ in
            #expect(isShown("mine") && isShown(nil))
            #expect(!isShown("installed"))
        }
    }

    /// Open Link in the page's own menu once put the linked page where the
    /// writing was.
    @Test func aLinkFollowedInThePageLeavesTheWritingThere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        defer { page.tearDown() }
        for _ in 0..<2_000 where !page.isReady { try await Task.sleep(for: .milliseconds(5)) }
        try #require(page.isReady)
        let before = WritingLink.open
        defer { WritingLink.open = before }
        var asked: [String] = []
        WritingLink.open = { asked.append($0.absoluteString) }
        for link in ["https://example.com/a", "lampbible://read?reference=1001001"] {
            _ = try await page.webView.callAsyncJavaScript("""
                const link = document.createElement('a')
                link.href = address
                document.body.append(link)
                link.click()
                await new Promise(done => setTimeout(done, 50))
                """, arguments: ["address": link], contentWorld: .page)
        }
        #expect(asked == ["https://example.com/a", "lampbible://read?reference=1001001"])
        _ = try await page.webView.callAsyncJavaScript(
            "location.href = 'https://example.com/b'; await new Promise(done => setTimeout(done, 50))",
            contentWorld: .page
        )
        #expect(asked.count == 2)
        #expect(page.webView.url?.isFileURL == true)
        #expect(try await page.webView.evaluateJavaScript("typeof window.editorAPI.load") as? String == "function")
        // A page whose process died is loaded again by the same road.
        page.prepareForReload()
        page.webView.reload()
        for _ in 0..<2_000 where !page.isReady { try await Task.sleep(for: .milliseconds(5)) }
        #expect(page.isReady)
    }
}
