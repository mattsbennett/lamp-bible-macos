import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

/// Books draws its shelf from what the window holds, reads behind it, and
/// reads a book's sections only as the book is opened.
@MainActor
struct BookShelfTests {
    /// Stands in for the library: hands out books, counts what is asked for,
    /// and holds the read of the books back while it is shut.
    @MainActor
    private final class Stub {
        var books: [LampBook]
        var booksRead = 0
        var sectionsRead: [String] = []
        var recordsRead = 0
        var failsBooks = false
        var failsTitles = false
        private var isShut = false
        private var holdsSections = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ ids: [String]) { books = ids.map(Self.book) }

        nonisolated static func book(_ id: String) -> LampBook {
            LampBook(id: id, title: "Book \(id)", language: "en")
        }

        nonisolated static func sections(_ id: String) -> [LampBookSection] {
            (1...3).map { number in
                LampBookSection(
                    id: "\(id)-\(number)", moduleID: id, sectionID: "s\(number)", type: "chapter",
                    title: "Section \(id)\(number)", depth: 0, orderIndex: number, contentJSON: "[]", content: ""
                )
            }
        }

        func shut() { isShut = true }

        func shutSections() { holdsSections = true }

        private func readSections(_ id: String) async -> [LampBookSection] {
            sectionsRead.append(id)
            if holdsSections { await withCheckedContinuation { waiting.append($0) } }
            return Self.sections(id)
        }

        func open() {
            (isShut, holdsSections) = (false, false)
            waiting.forEach { $0.resume() }
            waiting = []
        }

        private func pass() async {
            if isShut { await withCheckedContinuation { waiting.append($0) } }
        }

        private func readBooks() async throws -> [LampBook] {
            booksRead += 1
            let found = books
            await pass()
            if failsBooks { throw CocoaError(.fileReadNoPermission) }
            return found
        }

        private func title(_ section: String, of book: String) throws -> String? {
            if failsTitles { throw CocoaError(.fileReadNoPermission) }
            return Self.sections(book).first { $0.id == section }?.title
        }

        var reads: BookReads {
            BookReads(
                books: { _ in try await self.readBooks() },
                genres: { _ in [] },
                sections: { _, id in await self.readSections(id) },
                sectionTitle: { _, book, section in try await self.title(section, of: book) },
                positions: { self.recordsRead += 1; return $0.positions() }
            )
        }
    }

    @MainActor
    private final class Bench {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.bookshelf.")
        let model: LibraryModel
        let stub: Stub
        let shelf: BookShelf
        /// What Books is asked to open, let go as it is left.
        private var asked: (book: String?, section: String?)?
        private var window: NSWindow?
        private var host: NSHostingView<AnyView>?

        init(_ ids: [String] = ["a", "b", "c"], left: [(book: String, section: Int)] = []) {
            model = LibraryModel(
                library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil
            )
            stub = Stub(ids)
            shelf = BookShelf(reads: stub.reads, readingState: LampBookReadingStateStore(defaults: temporary.defaults))
            for (index, place) in left.enumerated() {
                shelf.readingState.save(
                    position: LampBookReadingPosition(
                        sectionID: "\(place.book)-\(place.section)",
                        updatedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
                    ),
                    for: place.book
                )
            }
        }

        func load() async throws {
            _ = try await shelf.load(from: model.library, openTitle: { _, _ in nil })
        }

        private func view(book: String?, section: String?, isShown: Bool = true) -> AnyView {
            asked = (book, section)
            return AnyView(
                NavigationStack {
                    BookModulesView(
                        shelf: shelf, initialBookID: book, initialSectionID: section,
                        left: { [weak self] in self?.asked = nil }, showImporter: {}, openReference: { _ in }
                    )
                }
                .environmentObject(model).defaultAppStorage(temporary.defaults)
                .environment(\.isPlaceShown, isShown)
            )
        }

        /// Books kept while another place shows, or back in view.
        func keep(isShown: Bool) {
            host?.rootView = view(book: asked?.book, section: asked?.section, isShown: isShown)
        }

        /// A new visit to Books, laid out once.
        func visit(book: String? = nil, section: String? = nil) {
            leave()
            let window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 1_100, height: 900),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view(book: book, section: section))
            window.contentView = host
            window.showOffScreen()
            host.layoutSubtreeIfNeeded()
            (self.window, self.host) = (window, host)
        }

        /// A link followed while Books shows.
        func ask(book: String, section: String? = nil) {
            host?.rootView = view(book: book, section: section)
        }

        func leave() {
            window?.contentView = nil
            window?.close()
            (window, host) = (nil, nil)
        }

        var names: [String] { SpokenElement.all(in: host).map(\.name) }
        func says(_ words: String) -> Bool { names.contains { $0.contains(words) } }
        func press(_ words: String) {
            SpokenElement.all(in: host).first { $0.name.contains(words) }?.press()
        }

        func until(_ done: () -> Bool) async throws {
            while !done() {
                host?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        /// Until whatever the last change began has been drawn.
        func settle() async {
            for _ in 0..<20 {
                host?.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
        }

        func tearDown() {
            leave()
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// The book last read was once read whole, all its text, to show a shelf
    /// that has none of it. It opens where it was left once it is chosen.
    @Test(.timeLimit(.minutes(5))) func theShelfReadsNoBookUntilOneIsOpened() async throws {
        let bench = Bench(left: [("a", 1), ("b", 2)])
        defer { bench.tearDown() }
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Book c") }
            await bench.settle()
            #expect(bench.stub.sectionsRead == [])
            #expect(bench.stub.recordsRead == 1)
            #expect(bench.shelf.continueReading.map(\.sectionTitle) == ["Section b2", "Section a1"])
            bench.press("Book b")
            try await bench.until { bench.says("Bookmark Section") && bench.says("Section b2") }
            #expect(bench.stub.sectionsRead == ["b"])
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-2")
        }
    }

    /// Coming back draws the shelf at once, then what has changed since.
    @Test(.timeLimit(.minutes(5))) func aReturnDrawsTheShelfBeforeAnythingIsRead() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.load()
        bench.stub.books = ["b", "d"].map(Stub.book)
        bench.shelf.readingState.save(position: LampBookReadingPosition(sectionID: "d-3"), for: "d")
        bench.stub.shut()
        try await withAssistiveReading {
            bench.visit()
            #expect(bench.says("Book a") && bench.says("Book c"))
            try await bench.until { bench.stub.booksRead == 2 }
            #expect(bench.says("Book a") && !bench.says("Book d"))
            bench.stub.open()
            try await bench.until { bench.says("Book d") && !bench.says("Book a") }
            #expect(bench.shelf.begun == ["d"])
            #expect(bench.shelf.continueReading.map(\.sectionTitle) == ["Section d3"])
        }
    }

    /// The window makes Books, then hands it the link a turn later, before
    /// the books have been read.
    @Test(.timeLimit(.minutes(5))) func aLinkArrivingBeforeTheBooksAreReadOpens() async throws {
        let bench = Bench(left: [("a", 1)])
        defer { bench.tearDown() }
        bench.stub.shut()
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.stub.booksRead == 1 }
            bench.ask(book: "c", section: "s2")
            await bench.settle()
            bench.stub.open()
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.stub.sectionsRead == ["c"])
            #expect(bench.shelf.readingState.position(for: "c")?.sectionID == "c-2")
        }
    }

    /// Books opened on a link reads that book once, though the shelf is read
    /// again behind it.
    @Test(.timeLimit(.minutes(5))) func aVisitOnALinkReadsItsBookOnce() async throws {
        let bench = Bench(left: [("a", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s3")
            try await bench.until { bench.says("Bookmark Section") && bench.stub.booksRead == 2 }
            await bench.settle()
            #expect(bench.stub.sectionsRead == ["b"])
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-3")
        }
    }

    /// Kept while another place shows, Books comes back to its shelf, or to
    /// the book of the link it was last opened with.
    @Test(.timeLimit(.minutes(5))) func aKeptBooksComesBackToItsShelfOrItsLink() async throws {
        let bench = Bench(left: [("a", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Book a") }
            bench.press("Book a")
            try await bench.until { bench.says("Bookmark Section") }
            bench.keep(isShown: false)
            await bench.settle()
            bench.keep(isShown: true)
            await bench.settle()
            #expect(bench.says("Book c") && !bench.says("Bookmark Section"))

            // A link opens its section once, and is asked again by name.
            for _ in 0..<2 {
                bench.ask(book: "b", section: "s2")
                try await bench.until { bench.says("Bookmark Section") }
                await bench.settle()
                #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-2")
                bench.keep(isShown: false)
                await bench.settle()
                #expect(!bench.says("Bookmark Section"))
                bench.keep(isShown: true)
                await bench.settle()
                #expect(bench.says("Book c") && !bench.says("Bookmark Section"))
            }
        }
    }

    /// Out of view, no place in a book is read, whatever is announced.
    @Test(.timeLimit(.minutes(5))) func aKeptBooksReadsNothingOutOfView() async throws {
        let bench = Bench(left: [("a", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit(book: "b")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            let read = bench.stub.recordsRead
            bench.keep(isShown: false)
            await bench.settle()
            NotificationCenter.default.post(name: .lampBookReadingStateChanged, object: nil)
            await bench.settle()
            #expect(bench.stub.recordsRead == read)
        }
    }

    /// Read on in another window, or on another device, a book opens there:
    /// kept at the section it had, it wrote that over the newer place.
    @Test(.timeLimit(.minutes(5))) func aKeptBookTakesUpANewerPlace() async throws {
        let bench = Bench(left: [("b", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s2")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.shelf.readingState.save(position: LampBookReadingPosition(sectionID: "b-3"), for: "b")
            bench.keep(isShown: true)
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-3")
            bench.press("Book b")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-3")
        }
    }

    /// Left while its sections are read, a book doesn't open.
    @Test(.timeLimit(.minutes(5))) func aBookLeftWhileItIsReadStaysShut() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.load()
        bench.stub.shutSections()
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s2")
            try await bench.until { bench.stub.sectionsRead == ["b"] }
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.open()
            await bench.settle()
            #expect(!bench.says("Bookmark Section"))
            #expect(bench.shelf.readingState.position(for: "b") == nil)
        }
    }

    /// A link to a book added since the shelf was read opens it; one to a
    /// book the library lacks leaves the shelf. An open book that has gone
    /// goes back to the shelf, not on to another.
    @Test(.timeLimit(.minutes(5))) func aLinkFindsABookAddedSinceAndARemovedBookGoesBackToTheShelf() async throws {
        let bench = Bench(left: [("a", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.stub.booksRead == 2 }
            await bench.settle()
            bench.stub.books.append(Stub.book("d"))
            bench.ask(book: "d")
            try await bench.until { bench.says("Bookmark Section") }
            #expect(bench.stub.sectionsRead == ["d"])
            bench.stub.books.removeLast()
            bench.ask(book: "missing")
            try await bench.until { bench.says("Book a") && !bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.stub.sectionsRead == ["d"])
            #expect(!bench.says("Book d"))
        }
    }

    /// A load overtaken by a newer one changes nothing, whichever ends last.
    @Test func anOvertakenLoadIsDropped() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.stub.shut()
        let first = Task { try await bench.shelf.load(from: bench.model.library, openTitle: { _, _ in nil }) }
        while bench.stub.booksRead < 1 { await Task.yield() }
        bench.stub.books = [Stub.book("d")]
        let second = Task { try await bench.shelf.load(from: bench.model.library, openTitle: { _, _ in nil }) }
        while bench.stub.booksRead < 2 { await Task.yield() }
        bench.stub.open()
        #expect(try await first.value == false)
        #expect(try await second.value)
        #expect(bench.shelf.books.map(\.id) == ["d"])
    }

    /// A read that fails keeps the shelf, and a title that can't be read the
    /// one it had.
    @Test func aFailedReadKeepsWhatTheShelfHeld() async throws {
        let bench = Bench(left: [("a", 2)])
        defer { bench.tearDown() }
        try await bench.load()
        bench.stub.failsTitles = true
        try await bench.load()
        #expect(bench.shelf.continueReading.map(\.sectionTitle) == ["Section a2"])
        bench.stub.failsBooks = true
        await #expect(throws: CocoaError.self) { try await bench.load() }
        #expect(bench.shelf.books.map(\.id) == ["a", "b", "c"] && bench.shelf.hasLoaded)
    }
}
