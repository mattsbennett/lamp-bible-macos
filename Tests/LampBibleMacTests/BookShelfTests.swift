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
        private var holdsPages = false
        private(set) var pagesHeld = 0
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
        /// Holds sections read but not shown yet.
        func shutPages() { holdsPages = true }

        /// The books' sections once they are updated.
        var updated: [String: [LampBookSection]] = [:]

        /// A section of three paragraphs, `p0` to `p2` or numbered from `first`.
        nonisolated static func written(_ id: String, _ number: Int, _ words: String, from first: Int = 0) -> LampBookSection {
            let blocks = (first..<first + 3).map {
                #"{"type":"paragraph","id":"p\#($0)","content":{"text":"\#(words) \#($0)"}}"#
            }
            return LampBookSection(
                id: "\(id)-\(number)", moduleID: id, sectionID: "s\(number)", type: "chapter",
                title: "Section \(id)\(number)", depth: 0, orderIndex: number,
                contentJSON: "[" + blocks.joined(separator: ",") + "]", content: words
            )
        }

        private func readSections(_ id: String) async -> [LampBookSection] {
            sectionsRead.append(id)
            if holdsSections { await withCheckedContinuation { waiting.append($0) } }
            return updated[id] ?? Self.sections(id)
        }

        func open() {
            (isShut, holdsSections, holdsPages) = (false, false, false)
            waiting.forEach { $0.resume() }
            waiting = []
        }

        private func pageReady() async {
            guard holdsPages else { return }
            pagesHeld += 1
            await withCheckedContinuation { waiting.append($0) }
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
                positions: { self.recordsRead += 1; return $0.positions() },
                prepared: { await self.pageReady() }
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
        private var anchor: String?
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
                        initialAnchor: Binding { [weak self] in self?.anchor } set: { [weak self] in self?.anchor = $0 },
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
        func visit(book: String? = nil, section: String? = nil, anchor: String? = nil) {
            leave()
            self.anchor = anchor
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

        func resize(width: CGFloat, height: CGFloat) {
            window?.setContentSize(NSSize(width: width, height: height))
            host?.layoutSubtreeIfNeeded()
        }

        /// A link followed while Books shows.
        func ask(book: String, section: String? = nil, anchor: String? = nil) {
            self.anchor = anchor
            host?.rootView = view(book: book, section: section)
        }

        /// Back in view, then the link a turn later, as a window gives it.
        func comeBack(to book: String, section: String? = nil, anchor: String? = nil) {
            host?.rootView = view(book: nil, section: nil)
            host?.layoutSubtreeIfNeeded()
            ask(book: book, section: section, anchor: anchor)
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

    /// Kept while another place shows, Books comes back to the book that was
    /// open, or to its shelf if that was showing, or to a link's book.
    @Test(.timeLimit(.minutes(5))) func aKeptBooksComesBackAsItWasLeftOrToItsLink() async throws {
        let bench = Bench(left: [("a", 2)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit()
            try await bench.until { bench.says("Book a") }
            bench.keep(isShown: false)
            await bench.settle()
            bench.keep(isShown: true)
            await bench.settle()
            #expect(bench.says("Book c") && !bench.says("Bookmark Section"))

            bench.press("Book a")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            let place = bench.shelf.readingState.position(for: "a")
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.shutSections()
            bench.keep(isShown: true)
            await bench.settle()
            // There before its sections are read again.
            #expect(bench.says("Bookmark Section") && !bench.says("Book c"))
            #expect(bench.shelf.readingState.position(for: "a") == place && place?.sectionID == "a-2")
            bench.stub.open()

            // A link into another book, then into the one open, then the
            // same link again after reading on.
            for (book, section) in [("b", 2), ("b", 1), ("b", 1), ("a", 1), ("a", 1)] {
                bench.keep(isShown: false)
                await bench.settle()
                bench.comeBack(to: book, section: "s\(section)")
                try await bench.until {
                    bench.shelf.readingState.position(for: book)?.sectionID == "\(book)-\(section)"
                        && bench.says("Bookmark Section")
                }
                await bench.settle()
                #expect(bench.shelf.readingState.position(for: book)?.sectionID == "\(book)-\(section)")
                bench.press("Next Section")
                await bench.settle()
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
            bench.keep(isShown: false)
            await bench.settle()
            let read = bench.stub.recordsRead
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
            try await bench.until { bench.says("Bookmark Section") }
            // The last section, so there is none after it.
            #expect(bench.stub.sectionsRead.count > 1 && !bench.says("Section b1"))
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-3")
        }
    }

    /// Read on in another window while this one showed it, too: what this one
    /// shows is what counts, not what was recorded as it was left.
    @Test(.timeLimit(.minutes(5))) func aBookReadOnBeforeBooksIsLeftOpensThere() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s1")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            bench.shelf.readingState.save(position: LampBookReadingPosition(sectionID: "b-3"), for: "b")
            bench.keep(isShown: false)
            await bench.settle()
            let read = bench.stub.sectionsRead.count
            bench.keep(isShown: true)
            try await bench.until { bench.stub.sectionsRead.count > read && bench.says("Bookmark Section") }
            await bench.settle()
            // Previous is there to press only past the first section.
            bench.press("Previous Section")
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-2")
        }
    }

    /// A book updated while it is out of view shows its new words, and a link
    /// to a section it didn't have opens that, at its block. A link to a book
    /// that isn't here shows the shelf, not the book left open.
    @Test(.timeLimit(.minutes(5))) func aKeptBookIsUpdatedAndFindsNewSections() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.load()
        bench.stub.updated["b"] = [Stub.written("b", 1, "Older")]
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s1")
            try await bench.until { bench.says("Older 0") }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.updated["b"] = [Stub.written("b", 1, "Newer"), Stub.written("b", 4, "Added")]
            bench.keep(isShown: true)
            try await bench.until { bench.says("Newer 0") }
            #expect(!bench.says("Older 0"))

            bench.stub.updated["b"]?.append(Stub.written("b", 5, "Last"))
            bench.keep(isShown: false)
            await bench.settle()
            bench.comeBack(to: "b", section: "s5", anchor: "p1")
            try await bench.until { bench.says("Last 0") }
            await bench.settle()
            let place = bench.shelf.readingState.position(for: "b")
            #expect(place?.sectionID == "b-5" && place?.blockIndex == 1)

            // One it has, read already, keeps its anchor too.
            bench.keep(isShown: false)
            await bench.settle()
            bench.ask(book: "b", section: "s4", anchor: "p2")
            try await bench.until { bench.says("Added 0") }
            await bench.settle()
            let next = bench.shelf.readingState.position(for: "b")
            #expect(next?.sectionID == "b-4" && next?.blockIndex == 2)

            bench.keep(isShown: false)
            await bench.settle()
            bench.comeBack(to: "missing", section: "s1")
            try await bench.until { bench.says("Book a") && !bench.says("Bookmark Section") }

            // A block added to a section it had.
            bench.ask(book: "b", section: "s1")
            try await bench.until { bench.says("Newer 0") }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.updated["b"] = [Stub.written("b", 1, "Newest", from: 3)]
            bench.comeBack(to: "b", section: "s1", anchor: "p4")
            try await bench.until { bench.says("Newest 3") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.blockIndex == 1)
        }
    }

    /// Left while its section is made ready, a book records nothing out of
    /// view, and comes back at a place recorded elsewhere meanwhile, before
    /// it was left or after.
    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func aSectionMadeReadyOutOfViewRecordsNothing(isReadOnBefore: Bool) async throws {
        let bench = Bench(left: [("b", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        bench.stub.shutPages()
        try await withAssistiveReading {
            bench.visit(book: "b")
            try await bench.until { bench.stub.pagesHeld == 1 }
            await bench.settle()
            let newer = LampBookReadingPosition(sectionID: "b-3")
            if isReadOnBefore { bench.shelf.readingState.save(position: newer, for: "b") }
            bench.keep(isShown: false)
            await bench.settle()
            if !isReadOnBefore { bench.shelf.readingState.save(position: newer, for: "b") }
            bench.stub.open()
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b") == newer)
            bench.keep(isShown: true)
            await bench.settle()
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b") == newer)
        }
    }

    /// A window resized brings other blocks into view, which isn't reading.
    @Test(.timeLimit(.minutes(5))) func aResizeRecordsNothingOverANewerPlace() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.load()
        let words = String(repeating: "In the beginning was the Word. ", count: 60)
        bench.stub.updated["b"] = [Stub.written("b", 1, words)]
        try await withAssistiveReading {
            bench.visit(book: "b", section: "s1", anchor: "p2")
            try await bench.until { bench.shelf.readingState.position(for: "b")?.blockIndex == 2 }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            let lacking = LampBookReadingPosition(sectionID: "b-9")
            bench.shelf.readingState.save(position: lacking, for: "b")
            bench.resize(width: 1_100, height: 1_900)
            bench.keep(isShown: true)
            await bench.settle()
            bench.resize(width: 1_600, height: 2_400)
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b") == lacking)
        }
    }

    /// Read elsewhere to a section this copy of the book lacks, that place
    /// stays recorded and the book as it was. Overtaken only once Books is
    /// back, a section not ready yet gives way to the newer place.
    @Test(.timeLimit(.minutes(5))) func aPlaceThisBookLacksIsKeptAndALateOneIsOpened() async throws {
        let bench = Bench(left: [("a", 1), ("b", 1)])
        defer { bench.tearDown() }
        try await bench.load()
        try await withAssistiveReading {
            bench.visit(book: "b")
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            let lacking = LampBookReadingPosition(sectionID: "b-9")
            bench.shelf.readingState.save(position: lacking, for: "b")
            bench.keep(isShown: true)
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b") == lacking && bench.says("Bookmark Section"))

            // Here once the book is updated, though the section left open is
            // changed with it.
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.updated["b"] = [Stub.written("b", 1, "Newer"), Stub.written("b", 9, "Added")]
            bench.keep(isShown: true)
            try await bench.until { bench.says("Added 0") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b") == lacking)

            // Left while it is read, then read elsewhere to one it lacks.
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.shutSections()
            bench.ask(book: "c")
            try await bench.until { bench.stub.sectionsRead.last == "c" }
            bench.keep(isShown: false)
            await bench.settle()
            let further = LampBookReadingPosition(sectionID: "c-9")
            bench.shelf.readingState.save(position: further, for: "c")
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "c") == further)
            // Going on from there is reading.
            bench.press("Next Section")
            try await bench.until { bench.shelf.readingState.position(for: "c")?.sectionID == "c-2" }

            bench.stub.shutPages()
            bench.ask(book: "a")
            try await bench.until { bench.stub.pagesHeld == 1 }
            bench.keep(isShown: false)
            await bench.settle()
            bench.keep(isShown: true)
            await bench.settle()
            bench.shelf.readingState.save(position: LampBookReadingPosition(sectionID: "a-3"), for: "a")
            bench.stub.open()
            await bench.settle()
            bench.press("Previous Section")
            try await bench.until { bench.shelf.readingState.position(for: "a")?.sectionID == "a-2" }
        }
    }

    /// Left before the shelf was first read, or the open book read again, a
    /// link is still followed on coming back.
    @Test(.timeLimit(.minutes(5))) func aLinkStillWaitingIsFollowedOnComingBack() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await withAssistiveReading {
            bench.stub.shut()
            bench.visit(book: "b", section: "s2")
            try await bench.until { bench.stub.booksRead == 1 }
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.shelf.readingState.position(for: "b")?.sectionID == "b-2" }
            await bench.settle()

            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.shut()
            bench.comeBack(to: "b", section: "s3")
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.shelf.readingState.position(for: "b")?.sectionID == "b-3" }
            await bench.settle()

            // Chosen, and left before its page was ready: chosen still.
            bench.stub.shutPages()
            bench.press("Previous Section")
            try await bench.until { bench.stub.pagesHeld == 1 }
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.shelf.readingState.position(for: "b")?.sectionID == "b-2" }
            await bench.settle()

            // To a block of a page not ready yet, which an update then moves.
            bench.stub.updated["a"] = [Stub.written("a", 1, "Older")]
            bench.stub.shutPages()
            bench.ask(book: "a", section: "s1", anchor: "p2")
            try await bench.until { bench.stub.pagesHeld == 2 }
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.updated["a"] = [Stub.written("a", 1, "Newer", from: 1)]
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.says("Newer 1") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "a")?.blockIndex == 1)

            // Read on elsewhere before coming back, the book opens there.
            bench.stub.updated["a"] = nil
            bench.ask(book: "c", section: "s1")
            try await bench.until { bench.shelf.readingState.position(for: "c") != nil }
            await bench.settle()
            bench.stub.shutPages()
            bench.ask(book: "a", section: "s2", anchor: "p2")
            try await bench.until { bench.stub.pagesHeld == 3 }
            bench.keep(isShown: false)
            await bench.settle()
            let newer = LampBookReadingPosition(sectionID: "a-3")
            bench.shelf.readingState.save(position: newer, for: "a")
            bench.stub.open()
            bench.keep(isShown: true)
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "a") == newer)

            // To a book just added, left before the shelf is read again; the
            // read of one visit ends with it.
            bench.stub.books.append(Stub.book("d"))
            bench.stub.shut()
            bench.ask(book: "d", section: "s2")
            await bench.settle()
            bench.keep(isShown: false)
            await bench.settle()
            bench.stub.open()
            await bench.settle()
            bench.keep(isShown: true)
            try await bench.until { bench.shelf.readingState.position(for: "d")?.sectionID == "d-2" }
        }
    }

    /// Left while its sections are read, a book opens only on coming back.
    @Test(.timeLimit(.minutes(5))) func aBookLeftWhileItIsReadOpensOnComingBack() async throws {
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
            bench.keep(isShown: true)
            try await bench.until { bench.says("Bookmark Section") }
            await bench.settle()
            #expect(bench.shelf.readingState.position(for: "b")?.sectionID == "b-2")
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
