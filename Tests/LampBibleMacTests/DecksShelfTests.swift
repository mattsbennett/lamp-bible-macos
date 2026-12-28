import AppKit
@testable import LampBibleMacSupport
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

/// Decks draws from the list the inbox keeps, and everything that writes
/// decks has that list read again.
@MainActor
struct DecksShelfTests {
    /// Stands in for the deck files. Reads wait while it is shut.
    private final class Disk: @unchecked Sendable {
        private let lock = NSCondition()
        private var held: Result<[SlideStudioInbox.DatedDeck], Error> = .success([])
        private var count = 0
        private var isShut = false

        var reads: Int { lock.withLock { count } }

        func hold(_ titles: String..., from date: Double = 0) {
            let decks = titles.map { title in
                SlideStudioInbox.DatedDeck(
                    deck: DecksShelfTests.deck(title), modified: Date(timeIntervalSince1970: 1_700_000_000 + date)
                )
            }
            lock.withLock { held = .success(decks) }
        }

        func fail() { lock.withLock { held = .failure(CocoaError(.fileReadNoPermission)) } }
        func shut() { lock.withLock { isShut = true } }
        func open() { lock.withLock { isShut = false; lock.broadcast() } }

        func read() throws -> [SlideStudioInbox.DatedDeck] {
            try lock.withLock {
                count += 1
                let found = held
                while isShut { lock.wait() }
                return try found.get()
            }
        }
    }

    nonisolated private static func deck(_ title: String) -> LampPresentationDeck {
        var deck = LampPresentationDeck.starter(title: title)
        deck.id = "deck-\(title)"
        deck.slides = deck.slides.enumerated().map { index, slide in
            var slide = slide
            slide.id = "\(title)-\(index)"
            for block in slide.blocks.indices { slide.blocks[block].id = "\(title)-\(index)-\(block)" }
            return slide
        }
        return deck
    }

    @MainActor
    private final class Bench {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.decks.")
        let model: LibraryModel
        let disk = Disk()
        let inbox: SlideStudioInbox
        private var window: NSWindow?

        init() {
            model = LibraryModel(
                library: LampLibrary(rootURL: root.appendingPathComponent("Library")), defaults: temporary.defaults,
                agentApplicationSupportURL: root.appendingPathComponent("Support")
            )
            let disk = disk
            inbox = SlideStudioInbox(read: { _ in try disk.read() })
        }

        private var host: NSHostingView<AnyView>?

        private func view(isShown: Bool) -> AnyView {
            AnyView(NavigationStack {
                PresentationsLibraryView(inbox: inbox, openWriting: { _ in })
            }.environmentObject(model).defaultAppStorage(temporary.defaults).environment(\.isPlaceShown, isShown))
        }

        /// Decks kept while another place shows, or back in view.
        func keep(isShown: Bool) { host?.rootView = view(isShown: isShown) }

        /// A new visit to Decks, laid out once.
        func visit() {
            leave()
            let window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 1_000, height: 700),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view(isShown: true))
            self.host = host
            window.contentView = host
            window.showOffScreen()
            host.layoutSubtreeIfNeeded()
            self.window = window
        }

        func leave() {
            window?.contentView = nil
            window?.close()
            window = nil
        }

        func says(_ words: String) -> Bool {
            SpokenElement.all(in: window?.contentView).contains { $0.name.contains(words) }
        }

        func until(_ done: () -> Bool) async throws {
            while !done() {
                window?.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func settle() async {
            for _ in 0..<20 {
                window?.contentView?.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
        }

        func tearDown() {
            disk.open()
            leave()
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test(.timeLimit(.minutes(5))) func aReturnListsTheDecksBeforeTheOneReadOfItsVisit() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.disk.hold("Advent", "Easter")
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Advent") && bench.says("Easter") }
            await bench.settle()
            #expect(bench.disk.reads == 1)
            bench.leave()
            bench.disk.shut()
            bench.disk.hold("Easter", "Lent")
            bench.visit()
            #expect(bench.says("Advent") && bench.says("Easter"))
            bench.disk.open()
            try await bench.until { bench.says("Lent") && !bench.says("Advent") }
            await bench.settle()
            #expect(bench.disk.reads == 2)
        }
    }

    /// Kept behind another place, Decks draws no deck saved meanwhile.
    @Test(.timeLimit(.minutes(5))) func aDeckSavedOutOfViewIsDrawnOnReturn() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.disk.hold("Advent")
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Advent") }
            bench.keep(isShown: false)
            await bench.settle()
            bench.disk.hold("Easter")
            bench.inbox.deckFilesChanged()
            try await bench.until { bench.inbox.decks.map(\.title) == ["Easter"] }
            await bench.settle()
            #expect(bench.says("Advent") && !bench.says("Easter"))
            bench.keep(isShown: true)
            try await bench.until { bench.says("Easter") && !bench.says("Advent") }
        }
    }

    /// A deck written while Decks is showing, or while it isn't.
    @Test(.timeLimit(.minutes(5))) func theListFollowsDecksWrittenAnywhere() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.disk.hold("Advent")
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Advent") }
            bench.disk.hold("Advent", "Easter")
            bench.inbox.deckFilesChanged()
            try await bench.until { bench.says("Easter") }
            bench.leave()
            bench.disk.hold("Lent")
            bench.inbox.lookAgain()
            try await bench.until { bench.inbox.kept?.decks?.map(\.deck.title) == ["Lent"] }
            #expect(bench.inbox.decks.map(\.title) == ["Lent"])
        }
    }

    @Test(.timeLimit(.minutes(5))) func aFailedReadIsNeverNoDecks() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.disk.fail()
        try await withAssistiveReading {
            bench.visit()
            #expect(!bench.says("No Decks Yet"))
            try await bench.until { bench.says("Unable to Open Decks") }
            #expect(!bench.says("No Decks Yet"))
            bench.disk.hold()
            bench.visit()
            try await bench.until { bench.says("No Decks Yet") }
            bench.disk.hold("Advent")
            bench.visit()
            try await bench.until { bench.says("Advent") }
            // Those listed already stay.
            bench.disk.fail()
            bench.visit()
            try await bench.until { bench.inbox.kept?.error != nil }
            await bench.settle()
            #expect(bench.says("Advent") && !bench.says("Unable to Open Decks"))
        }
    }

    /// A save changes a deck's date though none of its words.
    @Test(.timeLimit(.minutes(5))) func aDeckWrittenAgainIsListedWithItsNewDate() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        let root = bench.model.library.rootURL
        bench.disk.hold("Advent")
        bench.inbox.refreshDecks(rootURL: root)
        try await bench.until { bench.inbox.kept?.decks?.count == 1 }
        let revision = bench.inbox.revision
        bench.disk.hold("Advent", from: 60)
        bench.inbox.lookAgain()
        try await bench.until { bench.inbox.kept?.decks?.first?.modified == Date(timeIntervalSince1970: 1_700_000_060) }
        #expect(bench.inbox.revision > revision)
        // What Studio holds is what is listed: nothing to read.
        let reads = bench.disk.reads
        bench.inbox.note([Self.deck("Advent")], rootURL: root)
        await bench.settle()
        #expect(bench.disk.reads == reads)
        bench.disk.hold("Advent", "Easter")
        bench.inbox.note([Self.deck("Advent"), Self.deck("Easter")], rootURL: root)
        #expect(bench.inbox.decks.map(\.title) == ["Advent", "Easter"])
        try await bench.until { bench.inbox.kept?.decks?.count == 2 }
    }

    /// A list begun before a deck was renamed says nothing after it.
    @Test(.timeLimit(.minutes(5))) func anOvertakenReadIsDropped() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        let root = bench.model.library.rootURL
        bench.disk.hold("Advent")
        bench.disk.shut()
        bench.inbox.refreshDecks(rootURL: root)
        try await bench.until { bench.disk.reads == 1 }
        bench.disk.fail()
        bench.inbox.note([Self.deck("Easter")], rootURL: root)
        bench.disk.open()
        try await bench.until { bench.inbox.kept?.error != nil }
        #expect(bench.inbox.decks.map(\.title) == ["Easter"] && bench.inbox.kept?.decks == nil)
    }

    // MARK: What writes decks without a list in hand

    @Test(.timeLimit(.minutes(5))) func deletingAWritingAndImportingAndUndoingSaySo() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        let model = bench.model
        var told = 0
        model.decksMayHaveChanged = { told += 1 }
        _ = try await model.library.savePersonalDevotional(LampMeasure.OpenFixture.small.writing(root: bench.root))
        await model.refreshNow()
        let id = try #require(model.devotionals.first?.id)
        try await model.deletePersonalDevotional(id: id)
        #expect(told == 1)

        let file = bench.root.appendingPathComponent("talk.md")
        try "---\ntitle: \"Talk\"\n---\n\nText.".write(to: file, atomically: true, encoding: .utf8)
        let plan = try await model.library.planWritingImport(LampWritingImport.files(at: file))
        let item = try #require(plan.items.first)
        model.applyWritingImport(PendingWritingImport(sourceName: "talk.md", plan: plan), selecting: [item.id])
        try await bench.until { told == 2 }
        #expect(model.errorMessage == nil && model.lastWritingImport != nil)
        model.undoLastWritingImport()
        try await bench.until { told == 3 }
        #expect(model.errorMessage == nil && model.lastWritingImport == nil)
    }

    @Test(.timeLimit(.minutes(5))) func aPassThatBringsADeckDownSaysSo() async throws {
        let here = try SyncHarness()
        defer { here.tearDown() }
        let there = try SyncHarness(server: here.server)
        defer { there.tearDown() }
        var told = 0
        here.controller.decksMayHaveChanged = { told += 1 }
        #expect(await here.controller.sync(library: here.library))
        let before = told
        #expect(await here.controller.sync(library: here.library))
        #expect(told == before)
        try LampPresentationDeckStore(rootURL: there.root).save(Self.deck("Advent"))
        #expect(await there.controller.sync(library: there.library))
        #expect(await here.controller.sync(library: here.library))
        #expect(try LampPresentationDeckStore(rootURL: here.root).decks().map(\.title) == ["Advent"])
        #expect(told > before)

        // And one that takes it away again.
        try LampPresentationDeckStore(rootURL: there.root).delete(id: Self.deck("Advent").id)
        try LampPresentationDeckSync.recordDeletion(of: Self.deck("Advent").id, in: there.root)
        #expect(await there.controller.sync(library: there.library))
        let held = told
        #expect(await here.controller.sync(library: here.library))
        #expect(try LampPresentationDeckStore(rootURL: here.root).decks().isEmpty)
        #expect(told > held)
    }

    @Test(.timeLimit(.minutes(5))) func notesWorkedOutAgainSaySoWhereADeckWasRewritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampPresentationDeckStore(rootURL: root)
        try store.save(LampPresentationDeck(
            id: "advent", title: "Advent", source: .init(kind: .writing, id: "following"),
            slides: [.init(
                id: "one", layout: .titleAndBody, blocks: [.init(kind: .title, text: "One")],
                notesAnchor: "The opening words"
            )],
            speakerNotesSource: .manuscript
        ))
        let refresh = LampManuscriptNotesRefresh(settleInterval: .zero)
        let told = AsyncStream.makeStream(of: String.self)
        for id in ["other", "following"] {
            await refresh.schedule(.init(
                libraryRootURL: root, devotionalID: id, manuscript: "The opening words, at last.",
                rewrote: { told.continuation.yield(id) }
            ))
        }
        var first = told.stream.makeAsyncIterator()
        #expect(await first.next() == "following")
    }
}
