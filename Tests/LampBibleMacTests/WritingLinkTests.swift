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
        let pane = StudyPaneState()
        func isOpen(_ module: String?, in listed: [LampDevotional], from pane: StudyPaneState) -> Bool {
            LibraryRootView.isOpenElsewhere(
                WritingDestination(id: LampExactID(id), module: module.map { LampExactID($0) }), in: listed, from: pane
            )
        }
        #expect(!isOpen("mine", in: writings, from: pane))
        try await withEditor(of: id) { window in
            #expect(isOpen("mine", in: writings, from: pane) && isOpen(nil, in: writings, from: pane))
            #expect(!isOpen("installed", in: writings, from: pane))
            // The list still being read.
            #expect(!isOpen("installed", in: [writings[1]], from: pane))
            // The library window that has it, asked itself.
            let host = CommandPaletteWindows.Host(kind: .library)
            host.pane = pane
            CommandPaletteWindows.registry.register(host, in: window)
            #expect(!isOpen("mine", in: writings, from: pane))
            #expect(isOpen("mine", in: writings, from: StudyPaneState()))
        }
    }

    @Test func aWritingOpenElsewhereIsBroughtForwardWithItsAssistantIfAskedFor() async throws {
        let id = "elsewhere-\(UUID().uuidString)", pane = StudyPaneState()
        var asked = 0
        let watching = NotificationCenter.default.publisher(for: .lampShowWritingAssistant)
            .sink { if $0.object as? String == id { asked += 1 } }
        defer { watching.cancel() }
        func isShown(assistant: Bool) -> Bool {
            LibraryRootView.showOpenElsewhere(
                WritingDestination(id: LampExactID(id), showsAssistant: assistant), in: [], from: pane
            )
        }
        #expect(!isShown(assistant: true) && asked == 0)
        try await withEditor(of: id) { window in
            #expect(isShown(assistant: false) && window.broughtForward == 1 && asked == 0)
            #expect(isShown(assistant: true) && window.broughtForward == 2 && asked == 1)
        }
    }

    /// An editor's window that isn't drawing it is still the one that has it.
    @Test func aLinkFindsAnEditorItsWindowIsNotDrawing() async throws {
        let id = "hidden-\(UUID().uuidString)", link = LampMacLink.writing(id).url.absoluteString
        try await withEditor(of: id) { window in
            window.contentView?.isHidden = true
            #expect(OpenWritingEditors.window(showing: id) == nil)
            #expect(opened([link]).isEmpty && window.broughtForward == 1)
            // The registry holds it weakly.
            let library = CommandPaletteWindows.Host(kind: .library)
            withExtendedLifetime(library) {
                CommandPaletteWindows.registry.register(library, in: window)
                #expect(opened([link]) == [link] && window.broughtForward == 1)
            }
        }
    }

    /// Open Link in the page's own menu once put the linked page where the
    /// writing was.
    @Test func aLinkFollowedInThePageLeavesTheWritingThere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let page = TipTapEditorPool.shared.page(libraryRootURL: root, compact: false)
        defer { page.tearDown() }
        try await waitUntil("the page is ready") { page.isReady }
        let before = WritingLink.open
        defer { WritingLink.open = before }
        var asked: [String] = []
        WritingLink.open = { asked.append($0.absoluteString) }
        func click(_ link: String) async throws {
            let count = asked.count
            _ = try await page.webView.callAsyncJavaScript("""
                const link = document.createElement('a')
                link.href = address
                document.body.append(link)
                link.click()
                """, arguments: ["address": link], contentWorld: .page)
            try await waitUntil("the link is followed") { asked.count > count }
        }
        try await click("https://example.com/a")
        _ = try await page.webView.callAsyncJavaScript("location.href = 'https://example.com/b'", contentWorld: .page)
        // Decided after it, so it has been too.
        try await click("lampbible://read?reference=1001001")
        #expect(asked == ["https://example.com/a", "lampbible://read?reference=1001001"])
        #expect(page.webView.url?.isFileURL == true)
        #expect(try await page.webView.evaluateJavaScript("typeof window.editorAPI.load") as? String == "function")
        // A page whose process died is loaded again by the same road.
        page.prepareForReload()
        page.webView.reload()
        try await waitUntil("the page is ready again") { page.isReady }
    }
}
