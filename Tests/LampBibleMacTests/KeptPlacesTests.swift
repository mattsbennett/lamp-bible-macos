import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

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
        var commands: [LibrarySection: PlaceCommands] = [:]
    }

    struct Page: View {
        let section: LibrarySection
        let choice: Choice
        let log: Log
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.placeCommands) private var commands

        var body: some View {
            let _ = log.commands[section] = commands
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
                .placeChrome {
                    $0.navigationTitle("\(section)")
                        .searchable(text: .constant(""), placement: .toolbar)
                        .onAppear { log.note("\(section) chrome") }
                }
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

    /// Its toolbar stays for a turn. Its commands don't.
    @Test func aPlaceTakesNoCommandOnceAnotherIsChosen() async throws {
        let chrome = PlaceChrome()
        let bibles = PlaceCommands(section: .bibles, chrome: chrome), modules = PlaceCommands(section: .modules, chrome: chrome)
        chrome.follow(.bibles)
        #expect(bibles.areTaken && !modules.areTaken)
        chrome.follow(.modules)
        #expect(chrome.isUp(for: .bibles, shown: .modules))
        #expect(!bibles.areTaken && modules.areTaken)
        let host = CommandPaletteWindows.Host(kind: .library)
        let entry = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "bethany", title: "Bethany")
        host.publishPin(entry, in: bibles, by: UUID())
        #expect(host.pinnable == entry && host.pinToTake == nil)
        host.publishPin(entry, in: modules, by: UUID())
        #expect(host.pinToTake == entry)

        // And what steps a place through asks it.
        try await withWindow { choice, log, window in
            choice.shown = .bibles
            await settle(window)
            let page = try #require(log.commands[.bibles])
            #expect(page.areTaken)
            choice.shown = .modules
            await settle(window)
            #expect(!page.areTaken)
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

    /// Back before it had been told that it was gone, a place has the menus
    /// again: it has nothing new to say, so the one between must not have
    /// taken them for good.
    @Test func aPlaceBackAtOnceHasTheMenusAgain() throws {
        let host = CommandPaletteWindows.Host(kind: .library)
        let book = UUID(), reader = UUID()
        host.publish(.init(.section, .init(next: true)), by: book)
        host.publish(.init(.chapter, .init()), by: reader)
        #expect(host.steps?.kind == .chapter && host.isStepped(by: reader))
        host.publish(nil, by: reader)
        #expect(host.steps?.kind == .section && host.isStepped(by: book))

        let text = LampTextAppearance(
            size: 21, lineSpacing: 6, typeface: nil, defaultTypeface: nil, sizes: .readerText, lineSpacings: .readerLineSpacing
        )
        let larger = text.applying(.larger)
        host.publishText(text, by: book)
        host.publishText(larger, by: reader)
        #expect(host.text == larger && host.hasText(of: reader))
        host.publishText(nil, by: reader)
        #expect(host.text == text && host.hasText(of: book))

        let section = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "judea", title: "Villages of Judea")
        let article = LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: "words", key: "bethany", title: "Bethany")
        host.publishPin(section, by: book)
        host.publishPin(article, by: reader)
        #expect(host.pinnable == article && host.itemInFront == article.id)
        host.publishPin(nil, by: reader)
        #expect(host.pinnable == section && host.itemInFront == section.id)

        // The one going says so late, after the next has spoken.
        host.publish(.init(.chapter, .init()), by: reader)
        host.publish(nil, by: book)
        #expect(host.steps?.kind == .chapter)
        host.publish(nil, by: reader)
        #expect(host.steps == nil)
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

    /// The column puts a place smaller than itself in its corner.
    @Test func anEmptyPlaceFillsTheColumn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "empty-place-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let none = ChatsList(), unmatched = ChatsList(), writings = LibraryWritings()
        try await writings.read(quiet: false) { [] }
        await none.load(root: root, writings: writings)
        await unmatched.load(root: root, writings: writings)
        unmatched.search = "grace"
        #expect(none.matches?.isEmpty == true && unmatched.matches?.isEmpty == true)
        let column = CGSize(width: 900, height: 700)
        for (name, page) in [
            ("commentaries", AnyView(CommentariesView(shelf: LampCommentaryShelf([])) { _, _ in })),
            ("chats", AnyView(ChatsContent(list: none, root: root, open: { _, _ in }, openWriting: { _, _ in true }))),
            ("chats searched", AnyView(ChatsContent(list: unmatched, root: root, open: { _, _ in }, openWriting: { _, _ in true }))),
        ] {
            var size: CGSize?
            let view = NSHostingView(rootView: PlacesLayout {
                page.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            })
            view.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: column),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            window.contentView = view
            window.showOffScreen()
            await settle(window)
            #expect(size == column, "\(name)")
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

    /// AppKit takes one search field in a toolbar, and ends the app over a
    /// second.
    @Test func theToolbarHasOneSearchFieldWhereverTheReaderGoes() async throws {
        try await withWindow { choice, _, window in
            for section in LibrarySection.allCases + LibrarySection.allCases.reversed() {
                choice.shown = section
                await settle(window)
                let fields = window.toolbar?.items.filter { $0 is NSSearchToolbarItem } ?? []
                #expect(fields.count == (section == .reader ? 0 : 1), "\(section)")
            }
        }
    }

    /// A kept place that hangs its search field on itself leaves it in the
    /// toolbar beside the next place's.
    @Test func noKeptPlaceHangsAToolbarOnItself() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/LampBibleMac")
        for (file, view) in [
            ("Library/BiblesView.swift", "ModuleShelf"), ("Library/BookModulesView.swift", "BookModulesView"),
            ("Library/ChatsView.swift", "ChatsView"), ("Library/DevotionalsAndQuizzesView.swift", "QuizzesView"),
            ("Library/DictionariesView.swift", "DictionariesView"),
            ("Library/InstalledModulesView.swift", "InstalledModulesView"),
            ("Library/NotesAndHighlightsView.swift", "NotesAndHighlightsView"),
            ("Library/ReadingPlansView.swift", "ReadingPlansView"), ("Library/TodayView.swift", "TodayView"),
            ("Presentation/PresentationsLibraryView.swift", "PresentationsLibraryView"),
        ] {
            let source = try String(contentsOf: sources.appending(path: file), encoding: .utf8)
            let start = try #require(source.range(of: "struct \(view)\\b[^\n]*View", options: .regularExpression), "\(view)")
            let end = source.range(of: "\n}\n", range: start.upperBound..<source.endIndex)?.lowerBound ?? source.endIndex
            let body = source[start.upperBound..<end]
            #expect(body.contains(".placeChrome {"), "\(view)")
            for own in ["\n        .searchable(", "\n        .toolbar {", "\n        .navigationTitle("] {
                #expect(!body.contains(own), "\(view) has \(own) outside placeChrome")
            }
        }
    }
}
