import Foundation
import LampCore
import Observation

/// What Books reads from the library and from this Mac's record of reading,
/// each a function a test can replace.
struct BookReads: Sendable {
    var books: @Sendable (LampLibrary) async throws -> [LampBook] = { try await $0.bookModules() }
    /// The genres books are grouped by, from the bundle.
    var genres: @Sendable (LampLibrary) async throws -> [LampBookGenre] = { try await $0.bookGenres() }
    /// Every section of a book with its text, up to 6 MB of it: asked only
    /// for a book being opened.
    var sections: @Sendable (LampLibrary, String) async throws -> [LampBookSection] = {
        try await $0.bookSections(moduleID: $1)
    }
    var sectionTitle: @Sendable (LampLibrary, String, String) async throws -> String? = {
        try await $0.bookSectionTitle(moduleID: $1, sectionID: $2)
    }
    /// Where each book was left, by module ID. Each call decodes the whole
    /// record.
    var positions: @MainActor @Sendable (LampBookReadingStateStore) -> [String: LampBookReadingPosition] = {
        $0.positions()
    }
    /// Runs before a section made ready is shown, for a test to hold it.
    var prepared: @Sendable () async -> Void = {}
}

/// A book being read, and the section it was left in.
struct BookContinueReadingEntry: Identifiable, Equatable {
    let book: LampBook
    /// Absent when the book no longer has the section the position names,
    /// which a rebuilt module can do.
    let sectionTitle: String?

    var id: String { book.id }
}

/// The shelf of books as last read. A window holds one for as long as it is
/// open, so coming back to Books draws the shelf at once, and what has
/// changed since is read behind it.
@MainActor
@Observable
final class BookShelf {
    private(set) var books: [LampBook] = []
    /// Whether `books` has been read yet: until it has, an empty list is
    /// not news, and "No Books Installed" would flash before the library's
    /// books arrive.
    private(set) var hasLoaded = false
    private(set) var genres: [LampBookGenre] = []
    /// The books most recently read, with the section each was left in.
    private(set) var continueReading: [BookContinueReadingEntry] = []
    /// The books with a place kept in them, by module ID.
    private(set) var begun: Set<String> = []

    @ObservationIgnored let reads: BookReads
    /// Where this Mac keeps what is being read.
    @ObservationIgnored let readingState: LampBookReadingStateStore
    /// The latest read of the books, and of where they were left: an
    /// earlier one that ends after it changes nothing.
    @ObservationIgnored private var loading = 0
    @ObservationIgnored private var readingRefresh = 0

    init(reads: BookReads = BookReads(), readingState: LampBookReadingStateStore = LampBookReadingStateStore()) {
        self.reads = reads
        self.readingState = readingState
    }

    func holds(_ bookID: String?) -> Bool {
        books.contains { $0.id == bookID }
    }

    /// Reads the books, their genres and where each was left, and shows them
    /// together. False when a newer load has begun, which will do it instead.
    /// A failed read leaves the shelf as it was.
    func load(
        from library: LampLibrary, openTitle: @MainActor (_ moduleID: String, _ sectionID: String) -> String?
    ) async throws -> Bool {
        loading += 1
        let load = loading
        let found = try await reads.books(library)
        let foundGenres = try? await reads.genres(library)
        guard load == loading, !Task.isCancelled else { return false }
        readingRefresh += 1
        let refresh = readingRefresh
        let reading = await reading(of: found, in: library, openTitle: openTitle)
        guard load == loading else { return false }
        if books != found { books = found }
        if let foundGenres, genres != foundGenres { genres = foundGenres }
        if !hasLoaded { hasLoaded = true }
        if refresh == readingRefresh {
            show(reading)
        } else {
            // One asked for meanwhile read the places of the books before.
            await refreshReading(from: library, openTitle: openTitle)
        }
        return load == loading
    }

    /// Reads again where each book was left. The reader saves that as it
    /// goes and announces nothing.
    func refreshReading(
        from library: LampLibrary, openTitle: @MainActor (_ moduleID: String, _ sectionID: String) -> String?
    ) async {
        readingRefresh += 1
        let refresh = readingRefresh
        let reading = await reading(of: books, in: library, openTitle: openTitle)
        if refresh == readingRefresh { show(reading) }
    }

    /// The section each book was last found at, and its title.
    private var titles: [String: (sectionID: String, title: String?)] = [:]

    private typealias Reading = (begun: Set<String>, recent: [BookContinueReadingEntry])

    private func show(_ reading: Reading) {
        if begun != reading.begun { begun = reading.begun }
        if continueReading != reading.recent { continueReading = reading.recent }
    }

    /// Titles are asked for one at a time rather than by loading each book's
    /// sections, because that call carries every section's text with it. The
    /// open book's are loaded already, so its title is `openTitle`'s; asking
    /// its database while the reader was opening it could fail, and a failed
    /// read said "Resume reading" for a section with a perfectly good name.
    /// Another book keeps the title it had if its read fails.
    private func reading(
        of books: [LampBook], in library: LampLibrary, openTitle: @MainActor (String, String) -> String?
    ) async -> Reading {
        let positions = reads.positions(readingState)
        let left = books.compactMap { book in positions[book.id].map { (book: book, position: $0) } }
        var recent: [BookContinueReadingEntry] = []
        for item in left.sorted(by: { $0.position.updatedAt > $1.position.updatedAt }).prefix(3) {
            let title: String?
            if let open = openTitle(item.book.id, item.position.sectionID) {
                title = open
            } else {
                do {
                    title = try await reads.sectionTitle(library, item.book.id, item.position.sectionID)
                } catch {
                    title = titles[item.book.id].flatMap { $0.sectionID == item.position.sectionID ? $0.title : nil }
                }
            }
            titles[item.book.id] = (item.position.sectionID, title)
            recent.append(BookContinueReadingEntry(book: item.book, sectionTitle: title))
        }
        return (Set(left.map(\.book.id)), recent)
    }
}
