import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

/// The detail column keeps its places mounted, one of them in view.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct KeptPlacesTests {
    @MainActor @Observable final class Choice {
        var shown: LibrarySection? = .reader
        var aiEnabled = true
        var task = 0
    }

    @MainActor final class Log {
        var lines: [String] = []
        func note(_ line: String) { lines.append(line) }
        func count(_ line: String) -> Int { lines.count { $0 == line } }
        var sizes: [LibrarySection: CGSize] = [:]
    }

    struct Page: View {
        let section: LibrarySection
        let choice: Choice
        let log: Log
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let _ = log.note("\(section) \(isEnabled ? "enabled" : "disabled")")
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { log.sizes[section] = $0 }
                .onAppear { log.note("\(section) made") }
                .onDisappear { log.note("\(section) gone") }
                .onPlaceShown { log.note("\(section) shown") }
                .onPlaceHidden { log.note("\(section) hidden") }
                .placeTask(id: choice.task) {
                    log.note("\(section) task")
                    try? await Task.sleep(for: .seconds(3_600))
                    log.note("\(section) cancelled")
                }
                .placeChrome { $0.navigationTitle("\(section)").onAppear { log.note("\(section) chrome") } }
        }
    }

    struct Window: View {
        let choice: Choice
        let log: Log

        var body: some View {
            LibraryPlaceStack(shown: choice.shown, aiEnabled: choice.aiEnabled) { isShown, showsChrome in
                let _ = log.note("reader \(isShown) \(showsChrome)")
                Color.clear
            } place: { section in
                if let section { Page(section: section, choice: choice, log: log) } else { Text("None") }
            }
        }
    }

    private func withWindow(
        size: CGSize = CGSize(width: 600, height: 500),
        _ body: (Choice, Log, NSWindow) async throws -> Void
    ) async throws {
        let choice = Choice(), log = Log()
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let view = NSHostingView(rootView: Window(choice: choice, log: log))
        view.sizingOptions = []
        window.contentView = view
        window.showOffScreen()
        await settle(window)
        try await body(choice, log, window)
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<8 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { turned in onNextIdle { _ in turned.resume() } }
        }
    }

    @Test func aPlaceIsMadeOnceAndKept() async throws {
        try await withWindow { choice, log, window in
            #expect(log.count("bibles made") == 0, "a place was made before it was chosen")
            for section in [LibrarySection.bibles, .notesAndHighlights, .bibles, .reader, .bibles] {
                choice.shown = section
                await settle(window)
            }
            #expect(log.count("bibles made") == 1)
            #expect(log.count("bibles gone") == 0)
            #expect(log.count("bibles shown") == 3)
            #expect(log.count("bibles hidden") == 2)
        }
    }

    /// Its editor is put away, and the writing freed, as its views go.
    @Test func writingAndSearchAreMadeAnew() async throws {
        try await withWindow { choice, log, window in
            for section in [LibrarySection.devotionals, .search, .devotionals, .search, .reader] {
                choice.shown = section
                await settle(window)
            }
            for name in ["devotionals", "search"] {
                #expect(log.count("\(name) made") == 2)
                #expect(log.count("\(name) gone") == 2)
                #expect(log.count("\(name) hidden") == 2)
            }
        }
    }

    @Test func aPlaceOutOfViewIsOffAndItsTasksStop() async throws {
        try await withWindow { choice, log, window in
            choice.shown = .bibles
            await settle(window)
            #expect(log.count("bibles task") == 1)
            choice.shown = .modules
            await settle(window)
            #expect(log.count("bibles cancelled") == 1)
            #expect(log.lines.last { $0.hasSuffix("abled") && $0.hasPrefix("bibles") } == "bibles disabled")
            choice.task += 1
            await settle(window)
            #expect(log.count("bibles task") == 1, "a place out of view ran its task")
            choice.shown = .bibles
            await settle(window)
            #expect(log.count("bibles task") == 2)
            #expect(log.lines.last { $0.hasSuffix("abled") && $0.hasPrefix("bibles") } == "bibles enabled")
        }
    }

    /// The window has one place's title and toolbar, the shown one's, and
    /// a place gone past quickly never makes its own.
    @Test func theToolbarFollowsThePlaceShown() async throws {
        try await withWindow { choice, log, window in
            choice.shown = .bibles
            await settle(window)
            #expect(window.title == "bibles")
            #expect(log.lines.last { $0.hasPrefix("reader ") } == "reader false false")
            choice.shown = .devotionals
            await settle(window)
            #expect(window.title == "devotionals")
            choice.shown = .bibles
            await settle(window)
            #expect(window.title == "bibles")
            #expect(log.count("bibles chrome") == 2)
        }
    }

    @Test func theLastPlaceAskedForHasTheToolbar() async {
        let chrome = PlaceChrome()
        chrome.follow(.reader)
        #expect(chrome.section == .reader)
        chrome.follow(.bibles)
        #expect(chrome.section == .reader, "the toolbar didn't wait for the place")
        chrome.follow(.modules)
        await withCheckedContinuation { turned in onNextIdle { _ in turned.resume() } }
        #expect(chrome.section == .modules)
        #expect(!chrome.isUp(for: .modules, shown: .devotionals), "two places' toolbars at once")
    }

    @Test func aPlaceOutOfViewKeepsItsSize() async throws {
        try await withWindow { choice, log, window in
            choice.shown = .bibles
            await settle(window)
            choice.shown = .modules
            await settle(window)
            let before = try #require(log.sizes[.bibles])
            window.setContentSize(NSSize(width: 900, height: 700))
            await settle(window)
            #expect(log.sizes[.modules]?.width == 900)
            #expect(log.sizes[.bibles] == before, "a place out of view was laid out for the window's new size")
            choice.shown = .bibles
            await settle(window)
            #expect(log.sizes[.bibles]?.width == 900)
        }
    }

    @Test func turningAIOffLetsItsPlacesGo() async throws {
        try await withWindow { choice, log, window in
            choice.shown = .chats
            await settle(window)
            choice.shown = .reader
            choice.aiEnabled = false
            await settle(window)
            #expect(log.count("chats gone") == 1)
        }
    }
}
