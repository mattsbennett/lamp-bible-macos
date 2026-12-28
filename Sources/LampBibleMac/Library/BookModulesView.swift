import AppKit
import AVFoundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

/// How the book list is grouped.
enum BookGrouping: String, CaseIterable, Identifiable {
    case genre
    case none

    var id: Self { self }

    var title: String {
        switch self {
        case .genre: "Genre"
        case .none: "None"
        }
    }
}

struct BookReaderRequest: Codable, Hashable {
    var bookID: String?
    var sectionID: String?
    /// Tells one window asked for with no book from the next, which would
    /// otherwise be the same request and bring the first forward.
    var draftID: UUID?

    init(bookID: String? = nil, sectionID: String? = nil) {
        self.bookID = bookID
        self.sectionID = sectionID
        draftID = bookID == nil ? UUID() : nil
    }
}

struct BookModulesView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.readerReferenceActions) private var referenceActions
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("books.showsTableOfContents") private var showsTableOfContents = true
    /// How the book list is grouped: by genre unless the reader chose none.
    @AppStorage("books.groupBy") private var groupByRawValue = BookGrouping.genre.rawValue
    /// The shelf, rather than the book chosen from it.
    @State private var isShowingShelf = true
    /// What the shelf is narrowed to: title, author, or anything else the
    /// library holds about a book.
    @State private var shelfSearchText = ""
    /// The open book's sections, read when it is opened and at no other time.
    @State private var sections: [LampBookSection] = []
    /// The book `sections` were read for. Another chosen since is still
    /// being read.
    @State private var sectionsBookID: String?
    /// The book open, or last open: nil until one is asked for.
    @State private var selectedBookID: String?
    @State private var selectedSectionID: String?
    @State private var sectionSearchText = ""
    @State private var bookmarkIDs: Set<String> = []
    /// The book whose information sheet is open: the one being read, or
    /// one chosen from the shelf or the list without opening it.
    @State private var bookInformation: BookInformationRequest?
    @State private var bookToRemove: LampInstalledModule?
    @State private var booksError: String?
    /// Why the open book's sections could not be read.
    @State private var sectionsError: String?
    /// A block a link asked the section reader to show, until it does.
    @State private var anchorRequest: BookAnchorRequest?
    @State private var anchorSerial = 0
    /// A section a link in the text asked for in another book, shown once
    /// that book's sections have been read.
    @State private var linkedSection: BookLinkedSection?
    /// Links followed whose places are still being looked up: only the
    /// last lands, and moving by hand lands none.
    @State private var placeLookups = BookPlaceLookups()
    /// The section the latest link Lamp was opened with asks for, with its
    /// anchor (`BookOutsideLink`): state rather than read from the
    /// properties, which a load of sections already waiting holds as they
    /// were when it began.
    @State private var outsideLink: BookOutsideLink?
    /// The book that link asks for, until it opens or the books read next
    /// turn out not to hold it. State for the same reason.
    @State private var requestedBookID: String?
    /// The place the open book showed as Books was last left, to tell
    /// whether it has been read on elsewhere since.
    @State private var placeLeft: LampBookReadingPosition?
    /// A book left before it could be shown, to be opened on coming back,
    /// with the link it was being opened by.
    @State private var bookToReopen: BookToReopen?
    /// The open book's sections are from before Books was last left, and are
    /// being read again: a link waits for that, as the book may have been
    /// updated.
    @State private var isAwaitingReread = false
    /// The section showing for want of the one recorded, which this copy of
    /// the book lacks. It isn't recorded for opening,
    /// only once it is read on in, as that would lose a newer place.
    @State private var unchosenSectionID: String?
    /// The book was read elsewhere to a section it didn't have when it was
    /// left, which its sections as read again may hold.
    @State private var seeksNewerPlace = false
    /// How often Books has been left, so that a read begun on one visit
    /// changes nothing on the next.
    @State private var timesLeft = 0

    /// The books, as last read: the window's, so it is here from the first
    /// commit of every visit but the window's first.
    let shelf: BookShelf
    var initialBookID: String? = nil
    var initialSectionID: String? = nil
    /// The block of `initialSectionID` to open at, by its `id`. Cleared here
    /// once handed to the section's reader, so coming back to the book later
    /// opens it where it was left rather than at the link's block.
    var initialAnchor: Binding<String?> = .constant(nil)
    /// Runs as Books is left, for what it was asked to open to be let go.
    var left: () -> Void = {}
    @Environment(\.isPlaceShown) private var isPlaceShown
    var allowsStandaloneWindow = true
    let showImporter: () -> Void
    let openReference: (Int) -> Void

    private var readingState: LampBookReadingStateStore { shelf.readingState }
    private var books: [LampBook] { shelf.books }
    private var selectedBook: LampBook? {
        books.first { $0.id == selectedBookID }
    }

    private var errorMessage: String? { booksError ?? (isShowingShelf ? nil : sectionsError) }
    private var isReading: Bool { errorMessage == nil && shelf.hasLoaded && !books.isEmpty && !showsShelf }

    /// Only a section of the book chosen. Between choosing another book and
    /// its sections arriving, the old book's section was drawn as the new
    /// book's, and the reader saved it as where the new book was left —
    /// which named no section of it, so Continue Reading could not say where.
    private var selectedSection: LampBookSection? {
        BookSectionNeighbours.section(selectedSectionID, in: sections, openBookID: selectedBookID)
    }

    private var orderedSections: [LampBookSection] {
        sectionTree.flatMap(\.flattenedSections)
    }

    private var neighbours: BookSectionNeighbours? {
        BookSectionNeighbours(of: selectedSectionID, in: sections, openBookID: selectedBookID)
    }

    /// Sections whose number, titles or words hold the search. The words are
    /// core's `LampBookSection.content`, which reads a figure by its stored
    /// `content`; the reader draws a figure by its parts. They agree for a
    /// book built on core since 8e69210, which stores the projection of the
    /// parts there (decision 0068), and for a figure no part of which draws,
    /// which the reader draws by its `content` too. A figure book built
    /// before 8e69210 whose figures have parts draws words this search does
    /// not find: none is bundled or served.
    ///
    /// A table's own legend, drawn as a key under the table, is in `content`:
    /// core reads a table's legend either way (`LampBookDrawnText`), so a
    /// phrase only in such a key is found here. The book's full-text index
    /// holds it once the book is rebuilt on core since 1820e7a. The words
    /// are core's to give, not this filter's to read again.
    private var filteredSections: [LampBookSection] {
        let query = sectionSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sections }
        return orderedSections.filter { section in
            [section.number, section.title, section.subtitle, section.content]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var sectionTree: [BookSectionNode] {
        BookSectionNode.tree(from: sections)
    }

    private var bookmarkedSections: [LampBookSection] {
        orderedSections.filter { bookmarkIDs.contains($0.id) }
    }

    private var showsShelf: Bool { isShowingShelf }

    /// The books the shelf search finds; nil when there is no search.
    private var shelfMatches: Set<String>? {
        let query = LampSearchQuery(shelfSearchText)
        guard !query.isEmpty else { return nil }
        let genreNames = Dictionary(shelf.genres.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return Set(books.filter { book in
            book.matchesLibrarySearch(query, genreName: book.genre.flatMap { genreNames[$0] })
        }.map(\.id))
    }

    private func openFromShelf(_ bookID: String) {
        placeLookups.supersede()
        show(book: bookID)
    }

    /// Opens a book, newer than whatever link still waits for its own.
    private func show(book bookID: String) {
        requestedBookID = nil
        selectedBookID = bookID
        isShowingShelf = false
    }

    private var reloadID: String {
        model.modules
            .filter { $0.kind == .book }
            .map(\.id)
            .sorted()
            .joined(separator: "|")
    }

    var body: some View {
        // Once for the whole body, and only while a book is read: it puts
        // the book's sections in order.
        let neighbours = isReading ? neighbours : nil
        Group {
            if let errorMessage {
                ContentUnavailableView(
                    "Unable to Open Books",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !shelf.hasLoaded {
                Color.clear
            } else if books.isEmpty {
                LampEmptyState(
                    systemImage: LampLibraryPlace.books.systemImage,
                    caption: "Books",
                    title: "No Books Yet",
                    message: "Books you add stand here on a shelf, each keeping your place, with every passage they cite a click away."
                ) {
                    Button("Add Book…", systemImage: "plus", action: showImporter)
                        .buttonStyle(.lampProminent)
                }
            } else if showsShelf {
                BookShelfView(
                    books: books,
                    matches: shelfMatches,
                    genres: shelf.genres,
                    grouping: groupBy,
                    continueReading: shelf.continueReading,
                    begun: shelf.begun,
                    open: openFromShelf
                ) { book in
                    bookActions(book)
                }
            } else {
                BookReaderResizableLayout(
                    // A search's results are listed in the contents column,
                    // so it shows while there is one, hidden or not.
                    showsTableOfContents: showsTableOfContents || !sectionSearchText.isEmpty
                ) {
                    contentsList
                } reader: {
                    if let book = selectedBook, let section = selectedSection {
                        BookSectionReaderView(
                            book: book,
                            section: section,
                            previousSection: neighbours?.previous,
                            nextSection: neighbours?.next,
                            isBookmarked: bookmarkIDs.contains(section.id),
                            readingState: readingState,
                            libraryRootURL: model.library.rootURL,
                            openReference: openReference,
                            showBookInformation: {
                                if let selectedBookID { bookInformation = BookInformationRequest(id: selectedBookID) }
                            },
                            toggleBookmark: toggleCurrentBookmark,
                            selectSection: open,
                            prepared: shelf.reads.prepared,
                            wasLeft: { placeLeft = $0 },
                            isChosen: section.id != unchosenSectionID,
                            wasOvertaken: { openAtNewerPlace() },
                            anchorRequest: $anchorRequest
                        )
                        // Made anew when the book is updated under it.
                        .id(BookReaderIdentity(book: book, sectionID: section.id, content: section.contentJSON))
                        .environment(\.bookLinkActions, BookLinkActions(
                            open: { openPlace($0, otherwise: $1) },
                            followed: { placeLookups.supersede() }
                        ))
                    } else if selectedBookID == nil || sectionsBookID != selectedBookID {
                        // Being looked for, or its sections read.
                        Color.clear
                    } else {
                        ContentUnavailableView("Choose a Section", systemImage: "doc.text")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .placeChrome { chrome($0) }
        .toolbarLabelsFit(from: ToolbarLabelFit.books)
        .placeTask(id: reloadID) { await loadBooks() }
        .onChange(of: selectedBookID) { _, bookID in
            if linkedSection?.moduleID != bookID { linkedSection = nil }
            sectionSearchText = ""
            guard isPlaceShown else { return }
            Task {
                await loadSections()
                guard bookID == selectedBookID else { return }
                // Leaving a book is when its position was written, so the
                // list is only right again after the move.
                await loadContinueReading()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .lampBookReadingStateChanged)
        ) { _ in
            if let selectedBookID {
                bookmarkIDs = readingState.bookmarkIDs(for: selectedBookID)
            }
            if isPlaceShown { Task { await loadContinueReading() } }
        }
        .onChange(of: arrival, initial: true) { old, new in arrive(new, isBack: old == new || !old.isShown) }
        // The reader saves where it is as it goes, which nothing announces,
        // so what Continue Reading says is read again when it is shown and
        // as the reader moves through a book.
        .onChange(of: isShowingShelf) { _, showing in
            guard showing, isPlaceShown else { return }
            // Let go, so that choosing the book again reads it again.
            if sectionsError != nil {
                sectionsError = nil
                selectedBookID = nil
            }
            Task { await loadContinueReading() }
        }
        .onChange(of: selectedSectionID) { _, sectionID in
            // A section chosen by hand before the link's had drawn.
            if anchorRequest?.sectionRowID != sectionID { anchorRequest = nil }
            if sectionID != unchosenSectionID { unchosenSectionID = nil }
        }
        // After the reader has written the section it opened on.
        .placeTask(id: selectedSectionID) {
            guard selectedSectionID != nil, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            await loadContinueReading()
        }
        // Gone to another part of the Library, or its window closed: a link
        // still looked up then opened its web address in the browser.
        .onPlaceHidden {
            setAside()
            left()
        }
        .modifier(bookManagement)
        .modifier(sectionSteps(neighbours))
    }

    private struct BookToReopen {
        let id: String
        let outsideLink: BookOutsideLink?
        let linkedSection: BookLinkedSection?
        /// Its recorded place then. Read on elsewhere since, it opens there
        /// rather than at the link.
        let place: LampBookReadingPosition?
    }

    /// What Books is asked to show, and whether it is in view: one value, so
    /// that a link arriving as Books comes back is taken once.
    private struct Arrival: Equatable {
        let bookID: String?
        let sectionID: String?
        let isShown: Bool
    }

    private var arrival: Arrival {
        Arrival(bookID: initialBookID, sectionID: initialSectionID, isShown: isPlaceShown)
    }

    /// Opens what a link asks for, or else, coming back, the book that was
    /// open.
    private func arrive(_ asked: Arrival, isBack: Bool) {
        guard asked.isShown else { return }
        recordOutsideLink()
        guard let bookID = asked.bookID else {
            if isBack { comeBack() }
            return
        }
        bookToReopen = nil
        if shelf.holds(bookID) {
            // A link Lamp was opened with is newer than one in the text.
            placeLookups.supersede()
            if isBack, bookID == selectedBookID { comeBack() }
            show(book: bookID)
            // Into the book already open. Another's waits for its sections.
            if case let (section, anchor)? = takeOutsideLink() { showSection(section, anchor: anchor) }
        } else if !shelf.hasLoaded {
            // The read on its way says whether it is here.
            if isBack { isShowingShelf = false }
        } else if !isBack {
            // Installed since the books were read, or not at all: the read
            // says which. One is on its way to a Books just come back.
            Task { await loadBooks() }
        }
    }

    /// Leaves the book open as it stands, to be there on coming back. One
    /// still being read, or that couldn't be, is let go of and opened again
    /// then, as is one a link still waits for.
    private func setAside() {
        timesLeft += 1
        let open = isShowingShelf ? nil : selectedBookID
        // One whose page wasn't ready is followed again, in the book as it is
        // by then.
        if let anchorRequest, let section = selectedSection, anchorRequest.sectionRowID == section.id {
            outsideLink = BookOutsideLink(bookID: open, sectionID: section.sectionID, anchor: anchorRequest.anchor)
        }
        let isWaitedFor = requestedBookID != nil || outsideLink != nil || linkedSection != nil
        if let open, sectionsBookID == open, sectionsError == nil, !isWaitedFor {
            stopWaitingForLinks()
            isAwaitingReread = true
        } else {
            let reopening = (requestedBookID ?? open).map {
                BookToReopen(
                    id: $0, outsideLink: outsideLink, linkedSection: linkedSection, place: readingState.position(for: $0)
                )
            }
            leaveBook()
            bookToReopen = reopening
        }
    }

    /// The book that was open is still there, unless it has been read on in
    /// another window or on another device: then it opens at that place, as
    /// staying at the old one would write it over the newer.
    private func comeBack() {
        if let bookToReopen {
            self.bookToReopen = nil
            if readingState.position(for: bookToReopen.id) == bookToReopen.place {
                outsideLink = bookToReopen.outsideLink
                linkedSection = bookToReopen.linkedSection
            }
            if shelf.holds(bookToReopen.id) {
                show(book: bookToReopen.id)
            } else {
                requestedBookID = bookToReopen.id
            }
        } else if !isShowingShelf, let selectedBookID, readingState.position(for: selectedBookID) != placeLeft {
            openAtNewerPlace()
        }
        placeLeft = nil
    }

    /// Opens the book again where it is now recorded, and says whether it
    /// did: not at a section this copy of the book lacks, unless it proves to
    /// have it once read again.
    @discardableResult
    private func openAtNewerPlace() -> Bool {
        guard let selectedBookID, let place = readingState.position(for: selectedBookID) else { return false }
        guard sections.contains(where: { $0.id == place.sectionID }) else {
            seeksNewerPlace = isAwaitingReread
            unchosenSectionID = selectedSectionID
            return false
        }
        letGoOfSections()
        Task { await loadSections() }
        return true
    }

    private func stopWaitingForLinks() {
        placeLookups.supersede()
        requestedBookID = nil
        outsideLink = nil
        linkedSection = nil
    }

    /// Back to the shelf. The book is let go of whole, so one still being
    /// read doesn't open after all, and one opened again opens where it was
    /// last left, in any window or on any device.
    private func leaveBook() {
        stopWaitingForLinks()
        bookToReopen = nil
        isShowingShelf = true
        selectedBookID = nil
        letGoOfSections()
    }

    private func letGoOfSections() {
        sections = []
        isAwaitingReread = false
        seeksNewerPlace = false
        unchosenSectionID = nil
        sectionsBookID = nil
        sectionsError = nil
        selectedSectionID = nil
        bookmarkIDs = []
    }

    /// The window's title and toolbar while Books is shown.
    private func chrome(_ ground: Color) -> some View {
        searchField(ground)
            .navigationTitle(showsShelf ? "Books" : selectedBook?.title ?? "Books")
            .navigationSubtitle(showsShelf ? "" : selectedSection?.title ?? "")
            .toolbar {
                if !isShowingShelf {
                    ToolbarItem(placement: .navigation) {
                        Button("All Books", systemImage: "chevron.backward", action: leaveBook)
                        .help("Back to the shelf of books")
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if showsShelf, !books.isEmpty {
                        Menu {
                            Picker("Group By", selection: $groupByRawValue) {
                                ForEach(BookGrouping.allCases) { grouping in
                                    Text(grouping.title).tag(grouping.rawValue)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("Group", systemImage: "rectangle.3.group")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Group Books")
                        .help("Group books")
                    }

                    if !showsShelf {
                    Button {
                        showsTableOfContents.toggle()
                    } label: {
                        Label("Contents", systemImage: "list.bullet.indent")
                    }
                    .fittingToolbarLabel()
                    .accessibilityLabel(showsTableOfContents ? "Hide Table of Contents" : "Show Table of Contents")
                    .help(
                        showsTableOfContents
                            ? "Hide Table of Contents"
                            : "Show Table of Contents"
                    )
                    .accessibilityValue(showsTableOfContents ? "Shown" : "Hidden")

                    if allowsStandaloneWindow {
                        Button {
                            openWindow(
                                id: "book-reader",
                                value: BookReaderRequest(
                                    bookID: selectedBookID,
                                    sectionID: selectedSectionID
                                )
                            )
                        } label: {
                            Label("Open in Window", systemImage: "macwindow")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Open in Book Reader")
                        .help("Open the current book in a separate reader window")
                        .disabled(selectedBookID == nil)
                    }
                    }

                    if showsShelf {
                        Button(action: showImporter) {
                            Label("Add Book", systemImage: "plus")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Add Book…")
                            .help("Add a book: install a .lamp book module")
                    }
                }
            }
    }

    /// The shelf's search, or the open book's; none where there is neither.
    @ViewBuilder
    private func searchField(_ ground: Color) -> some View {
        if errorMessage != nil || !shelf.hasLoaded || books.isEmpty {
            ground
        } else if showsShelf {
            ground.searchable(text: $shelfSearchText, prompt: "Title, author, or subject")
        } else {
            ground.searchable(text: $sectionSearchText, prompt: "Search this book")
        }
    }

    /// Go's step pair, by section while one is open. Here rather than in the
    /// section's reader, which is another view for each section.
    private func sectionSteps(_ shown: BookSectionNeighbours?) -> TakesSteps {
        TakesSteps(steps: isReading ? shown?.steps : nil) { forward in
            // As the book stands now, which may be past what was drawn.
            guard let section = forward ? neighbours?.next : neighbours?.previous else { return }
            open(section)
        }
    }

    private func open(_ section: LampBookSection) {
        placeLookups.supersede()
        selectedSectionID = section.id
    }

    /// A book's information sheet and the question before removing one,
    /// kept out of `body`, which is at the type checker's limit.
    private var bookManagement: some ViewModifier {
        BookManagementModifier(
            bookInformation: $bookInformation,
            bookToRemove: $bookToRemove,
            books: books,
            openBookID: selectedBookID,
            openBookSectionCount: sections.isEmpty || sectionsBookID != selectedBookID ? nil : sections.count,
            libraryRootURL: model.library.rootURL,
            removableModule: removableModule(for:),
            remove: remove(_:)
        )
    }

    /// The installed module behind a book, if it can be removed. A book that
    /// came with Lamp cannot: the next launch would only put it back.
    private func removableModule(for bookID: String) -> LampInstalledModule? {
        model.modules.first { $0.id == bookID && $0.kind == .book && !$0.isBundled }
    }

    private func remove(_ module: LampInstalledModule) {
        // Back to the shelf rather than on to whatever book is chosen next,
        // which the reader did not ask for.
        if module.id == selectedBookID { isShowingShelf = true }
        model.remove(module)
    }

    /// What a book offers from the shelf and Continue Reading.
    @ViewBuilder
    private func bookActions(_ book: LampBook) -> some View {
        Button("Book Information", systemImage: "info.circle") {
            bookInformation = BookInformationRequest(id: book.id)
        }
        if let module = removableModule(for: book.id) {
            Divider()
            Button("Remove Book…", systemImage: "trash", role: .destructive) {
                bookToRemove = module
            }
        }
    }

    private var groupBy: BookGrouping {
        BookGrouping(rawValue: groupByRawValue) ?? .genre
    }

    private var contentsList: some View {
        List(selection: Binding(
            get: { selectedSectionID },
            set: { sectionID in
                // Only a section chosen, never the list echoing one.
                if sectionID != nil, sectionID != selectedSectionID { placeLookups.supersede() }
                selectedSectionID = sectionID
            }
        )) {
            if !sectionSearchText.isEmpty {
                Section("Search Results") {
                    ForEach(filteredSections) { section in
                        sectionRow(section, showsDepth: true)
                    }
                }
            } else {
                if !bookmarkedSections.isEmpty {
                    Section("Bookmarks") {
                        ForEach(bookmarkedSections) { section in
                            sectionRow(section, showsDepth: false)
                        }
                    }
                }
                Section {
                    OutlineGroup(sectionTree, children: \.outlineChildren) { node in
                        sectionRow(node.section, showsDepth: false)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Contents")
                        if let subtitle = selectedBook?.subtitle, !subtitle.isEmpty {
                            Text(subtitle).textCase(nil)
                        }
                    }
                }
            }
        }
        .overlay {
            if !sectionSearchText.isEmpty, filteredSections.isEmpty {
                ContentUnavailableView.search(text: sectionSearchText)
            }
        }
        .listStyle(.inset)
    }

    /// A contents entry: its number in a column of its own, so wrapped
    /// titles hang clear of it and the numbers line up down the list.
    ///
    /// The type's icon is kept for entries with no number — the front and
    /// back matter, appendices, parts — where it is what says what they are.
    /// On every numbered chapter it was the same faint page, row after row.
    private func sectionRow(_ section: LampBookSection, showsDepth: Bool) -> some View {
        // A number short enough for the column ("12", "IV") stands in it; a
        // longer one ("Part 1, Chapter 1") was folded a letter or two to the
        // line there, so it goes above the title instead, small.
        let number = section.number.flatMap { $0.isEmpty ? nil : $0 }
        let numberFitsColumn = (number?.count ?? 0) <= 4
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let number, numberFitsColumn {
                    Text(number)
                        .monospacedDigit()
                } else if number == nil {
                    Image(systemName: sectionIcon(section.type))
                        .imageScale(.small)
                } else {
                    // The column kept, so the title lines up with the rest.
                    Color.clear.frame(height: 1)
                }
            }
            .foregroundStyle(Color.lampSecondaryText)
            .frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                if let number, !numberFitsColumn {
                    Text(number)
                        .font(.system(size: LampMetrics.listCaptionSize))
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(section.title)
                        .font(.system(size: LampMetrics.listTitleSize))
                        .fixedSize(horizontal: false, vertical: true)
                    if bookmarkIDs.contains(section.id) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                }
                if let subtitle = section.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: LampMetrics.listCaptionSize))
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.leading, showsDepth ? CGFloat(section.depth) * 10 : 0)
        .listRowSeparator(.hidden)
        .tag(Optional(section.id))
        .lampListRow(isSelected: selectedSectionID == section.id)
    }

    private func sectionIcon(_ type: String) -> String {
        switch type {
        case "part": "folder"
        case "chapter": "doc.text"
        case "front-matter", "back-matter": "doc.plaintext"
        case "appendix": "paperclip"
        default: "text.alignleft"
        }
    }

    /// Shows a section of the open book, at the block whose `id` is
    /// `anchor` when there is one.
    private func showSection(_ section: LampBookSection, anchor: String?) {
        unchosenSectionID = nil
        selectedSectionID = section.id
        isShowingShelf = false
        // A link with no anchor opens the section as it is, so an older
        // link's anchor still waiting for the section to prepare is dropped.
        guard let anchor else { anchorRequest = nil; return }
        anchorSerial += 1
        anchorRequest = BookAnchorRequest(
            sectionRowID: section.id, anchor: anchor, serial: anchorSerial, content: section.contentJSON
        )
    }

    /// The link Lamp was just opened with, its book, section and anchor
    /// read together, replacing any still waiting for its book.
    private func recordOutsideLink() {
        outsideLink = BookOutsideLink(
            bookID: initialBookID,
            sectionID: initialSectionID,
            anchor: initialAnchor.wrappedValue
        )
        requestedBookID = initialBookID
    }

    /// The section and anchor the waiting outside link opens, once its own
    /// book's sections are read. Spent then, found or not; the anchor is
    /// cleared where it came from, so coming back to the book later opens it
    /// where it was left rather than at the link's block.
    private func takeOutsideLink() -> (LampBookSection, String?)? {
        guard !isAwaitingReread, let link = outsideLink else { return nil }
        let outcome = link.outcome(in: sections, openBookID: selectedBookID)
        if outcome == .waiting { return nil }
        outsideLink = nil
        if initialAnchor.wrappedValue != nil { initialAnchor.wrappedValue = nil }
        guard case .open(let section, let anchor) = outcome else { return nil }
        return (section, anchor)
    }

    /// A link in a book's text to a place in the app (`BookLinkActions`):
    /// a book, opened here, in this window, standalone or not. What it cannot
    /// show — a book not installed, or a section it does not have
    /// (`BookPlaceRoute.opening`) — calls `otherwise`, and the text opens it
    /// its own way. Only the last link followed does either, and none once
    /// the view has gone (`BookPlaceLookups`).
    private func openPlace(_ link: LampApplicationLink, otherwise: @escaping @MainActor () -> Void) {
        let lookup = placeLookups.begin()
        guard let route = BookPlaceRoute(link: link, bookIDs: books.map(\.id)) else { return otherwise() }
        if case .commentary(let link) = route {
            // A commentary's note or front matter: read by core's resolver,
            // and where it finds a place, opened in this window's reader and
            // commentary pane (the owner's call, M4); else `otherwise`, a
            // see-note citation's preview or a link's web address.
            let library = model.library
            let installed = model.commentaries.map(\.id)
            // The reader tab and its token, taken at the click, carried
            // through the read: a newer link begun meanwhile wins (Codex,
            // round 4).
            let pending = referenceActions.beginCommentaryLink()
            Task {
                let destination = try? await CommentaryLinkReader.read(link, installed: installed) {
                    try await library.resolveCommentaryLink($0)
                }
                guard placeLookups.isLatest(lookup) else { return }
                if case .place? = destination, let destination {
                    if referenceActions.opensTabs {
                        // The destination read here, under this lookup, to
                        // the end: no second read under another (Codex,
                        // round 3).
                        referenceActions.followCommentary(.destination(destination), pending, { placeLookups.isLatest(lookup) })
                    } else {
                        // The standalone book window has no reader: the
                        // link goes to a library window by the app's own
                        // address, which reads it there.
                        referenceActions.openPlace(link)
                    }
                } else {
                    otherwise()
                }
            }
            return
        }
        let library = model.library
        Task {
            let opening = await route.opening(
                sections: { moduleID in
                    // The open book's are read already.
                    if moduleID == selectedBookID, !isAwaitingReread,
                       sections.contains(where: { $0.moduleID == moduleID }) {
                        return sections
                    }
                    return try await library.bookSections(moduleID: moduleID)
                }
            )
            switch placeLookups.outcome(of: lookup, found: opening) {
            case .superseded:
                return
            case .otherwise:
                otherwise()
            case .open(.book(let moduleID)):
                linkedSection = nil
                show(book: moduleID)
            case .open(.section(let moduleID, let section, let read, let anchor)):
                if moduleID == selectedBookID, sections.contains(where: { $0.id == section.id }) {
                    showSection(section, anchor: anchor)
                } else {
                    linkedSection = BookLinkedSection(
                        moduleID: moduleID, sectionRowID: section.id, anchor: anchor, sections: read
                    )
                    show(book: moduleID)
                }
            }
        }
    }

    private func toggleCurrentBookmark() {
        guard let selectedBookID, let selectedSectionID else { return }
        let isBookmarked = readingState.toggleBookmark(
            sectionID: selectedSectionID,
            for: selectedBookID
        )
        if isBookmarked {
            bookmarkIDs.insert(selectedSectionID)
        } else {
            bookmarkIDs.remove(selectedSectionID)
        }
    }

    private func loadContinueReading() async {
        await shelf.refreshReading(from: model.library, openTitle: openTitle)
    }

    /// The title of a section of the open book, read with it.
    private func openTitle(_ moduleID: String, _ sectionID: String) -> String? {
        guard moduleID == selectedBookID else { return nil }
        return sections.first { $0.id == sectionID && $0.moduleID == moduleID }?.title
    }

    /// Reads the shelf again, and opens the book a link waits for. No other
    /// book is chosen, so none is read, until the reader opens one.
    private func loadBooks() async {
        // A book opened during the read is read as it opens.
        let visit = timesLeft
        let wasOpen = (sectionsBookID != nil && sectionsBookID == selectedBookID) || sectionsError != nil
        do {
            guard try await shelf.load(from: model.library, openTitle: openTitle), !Task.isCancelled,
                  visit == timesLeft else { return }
        } catch {
            guard !Task.isCancelled, visit == timesLeft else { return }
            booksError = error.localizedDescription
            return
        }
        booksError = nil
        let requested = requestedBookID
        requestedBookID = nil
        if let requested, shelf.holds(requested) {
            let isOpen = wasOpen && requested == selectedBookID
            show(book: requested)
            if isOpen { await loadSections() }
        } else if requested != nil || !shelf.holds(selectedBookID) {
            // A link asked for a book that isn't here, or the one open has
            // gone, removed from Modules or from another window.
            leaveBook()
        } else if isShowingShelf {
            // The book open before is read again if it is chosen again.
            selectedBookID = nil
        } else if wasOpen {
            await loadSections()
        }
    }

    private func loadSections() async {
        guard let bookID = selectedBookID else { return letGoOfSections() }
        let visit = timesLeft
        do {
            let read: [LampBookSection]
            // A link's book was read to find its section before it opened.
            if let linkedSection, linkedSection.moduleID == bookID {
                read = linkedSection.sections
            } else {
                read = try await shelf.reads.sections(model.library, bookID)
            }
            // Another book chosen meanwhile reads its own.
            guard bookID == selectedBookID, visit == timesLeft else { return }
            sections = read
            isAwaitingReread = false
            sectionsBookID = bookID
            bookmarkIDs = readingState.bookmarkIDs(for: bookID)
            sectionsError = nil
            let recorded = readingState.position(for: bookID)?.sectionID
            let isRecordedNew = seeksNewerPlace && sections.contains { $0.id == recorded }
            seeksNewerPlace = false
            let linked = linkedSection?.moduleID == bookID ? linkedSection : nil
            if linked != nil { linkedSection = nil }
            // Read now, after the wait, so a link that arrived during it is
            // the one opened, with its own anchor.
            let requested = takeOutsideLink()
            if let linked, let section = sections.first(where: { $0.id == linked.sectionRowID }) {
                showSection(section, anchor: linked.anchor)
            } else if case let (section, anchor)? = requested {
                showSection(section, anchor: anchor)
            } else if isRecordedNew || !sections.contains(where: { $0.id == selectedSectionID }) {
                let section = sections.first { $0.id == recorded } ?? sections.first
                unchosenSectionID = section?.id
                selectedSectionID = section?.id
            }
        } catch {
            guard bookID == selectedBookID, visit == timesLeft else { return }
            letGoOfSections()
            sectionsError = error.localizedDescription
        }
    }
}

private struct BookReaderResizableLayout<
    TableOfContents: View,
    Reader: View
>: View {
    let showsTableOfContents: Bool
    let tableOfContents: TableOfContents
    let reader: Reader

    @State private var preferredTableOfContentsWidth = 250.0

    private let minimumTableOfContentsWidth: CGFloat = 160
    private let maximumTableOfContentsWidth: CGFloat = 270

    init(
        showsTableOfContents: Bool,
        @ViewBuilder tableOfContents: () -> TableOfContents,
        @ViewBuilder reader: () -> Reader
    ) {
        self.showsTableOfContents = showsTableOfContents
        self.tableOfContents = tableOfContents()
        self.reader = reader()
    }

    var body: some View {
        HStack(spacing: 0) {
            if showsTableOfContents {
                tableOfContents
                    .frame(width: tableOfContentsWidth)
                LampColumnResizeHandle(
                    preferredWidth: $preferredTableOfContentsWidth,
                    displayedWidth: Double(tableOfContentsWidth),
                    minimumWidth: Double(minimumTableOfContentsWidth),
                    maximumWidth: Double(maximumTableOfContentsWidth),
                    label: "Resize Table of Contents"
                )
            }
            reader
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(2)
        }
    }

    private var tableOfContentsWidth: CGFloat {
        min(
            max(CGFloat(preferredTableOfContentsWidth), minimumTableOfContentsWidth),
            maximumTableOfContentsWidth
        )
    }
}

/// The rule between a list column and the page beside it, dragged to
/// resize the list. Shared by Books and Writing, so their columns behave
/// alike: a stored width the layout keeps, where `HSplitView` re-sized the
/// list whenever the page beside it changed.
///
/// The grip is an AppKit view of its own. A SwiftUI hover pushing the resize
/// cursor lost to the list beside it, whose scroll view sets the arrow as the
/// pointer moves, so the column could be dragged with no sign it could be:
/// a cursor rect and a cursor update in a view on top hold.
struct LampColumnResizeHandle: View {
    @Binding var preferredWidth: Double
    let displayedWidth: Double
    let minimumWidth: Double
    let maximumWidth: Double
    let label: String

    @State private var widthAtDragStart: Double?

    var body: some View {
        Divider()
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                LampColumnResizeGrip(
                    onDrag: { translation in
                        let start = widthAtDragStart ?? displayedWidth
                        widthAtDragStart = start
                        preferredWidth = clamped(start + translation)
                    },
                    onEnd: { widthAtDragStart = nil }
                )
                .frame(width: 9)
            }
            .help(label)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(displayedWidth.rounded())) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    preferredWidth = clamped(displayedWidth + 20)
                case .decrement:
                    preferredWidth = clamped(displayedWidth - 20)
                @unknown default:
                    break
                }
            }
            .zIndex(1)
    }

    private func clamped(_ width: Double) -> Double {
        min(max(width, minimumWidth), maximumWidth)
    }
}

/// The handle's hit area: shows the resize cursor wherever the pointer is
/// over it, and reports a drag as the distance moved since it began.
private struct LampColumnResizeGrip: NSViewRepresentable {
    let onDrag: (Double) -> Void
    let onEnd: () -> Void
    @Environment(\.isPlaceShown) private var isPlaceShown

    func makeNSView(context: Context) -> GripView { GripView() }

    func updateNSView(_ view: GripView, context: Context) {
        view.isShown = isPlaceShown
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    final class GripView: NSView {
        var onDrag: ((Double) -> Void)?
        var onEnd: (() -> Void)?
        /// A kept place's columns lie under the place shown, which would
        /// have shown this one's cursor.
        var isShown = true {
            didSet { if isShown != oldValue { window?.invalidateCursorRects(for: self) } }
        }
        private var dragStartX: CGFloat?
        private var tracking: NSTrackingArea?

        override func resetCursorRects() {
            if isShown { addCursorRect(bounds, cursor: .resizeLeftRight) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            tracking = area
        }

        override func cursorUpdate(with event: NSEvent) {
            guard isShown else { return super.cursorUpdate(with: event) }
            NSCursor.resizeLeftRight.set()
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            dragStartX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragStartX else { return }
            NSCursor.resizeLeftRight.set()
            onDrag?(Double(event.locationInWindow.x - dragStartX))
        }

        override func mouseUp(with event: NSEvent) {
            dragStartX = nil
            onEnd?()
        }
    }
}

/// The books as a shelf of covers, as Modules shows the library: the books
/// being read first, with the section each was left in, then every book,
/// grouped by genre unless the reader chose otherwise. Choosing one opens it.
private struct BookShelfView<Actions: View>: View {
    let books: [LampBook]
    /// The books a search found, or nil when there is no search. A search
    /// shows what it found and nothing else, so Continue Reading stands
    /// aside while there is one.
    let matches: Set<String>?
    let genres: [LampBookGenre]
    let grouping: BookGrouping
    let continueReading: [BookContinueReadingEntry]
    /// The books with a place kept in them, by module ID.
    let begun: Set<String>
    let open: (String) -> Void
    /// A book's information and removal, on its context menu.
    @ViewBuilder let actions: (LampBook) -> Actions

    private static var coverWidth: CGFloat { 148 }

    private let columns = [
        GridItem(.adaptive(minimum: coverWidth, maximum: 172), spacing: 28, alignment: .top)
    ]

    /// Three across, as Modules sets the reader's own collections.
    private let continueColumns = [
        GridItem(.flexible(), spacing: 16, alignment: .top),
        GridItem(.flexible(), spacing: 16, alignment: .top),
        GridItem(.flexible(), spacing: 16, alignment: .top),
    ]

    private var isSearching: Bool { matches != nil }

    /// Each shelf's books with the place each has on the whole shelf, which
    /// picks its cover. Placed before a search narrows them, so a book found
    /// by a search keeps the cover it has on the shelf.
    private struct PlacedBook: Identifiable {
        let book: LampBook
        let position: Int
        var id: String { book.id }
    }

    private struct Shelf: Identifiable {
        let title: String
        let books: [PlacedBook]
        var id: String { title }
    }

    private var shelves: [Shelf] {
        let all: [(title: String, books: [LampBook])]
        if grouping == .genre {
            let sections = LampBookGenre.grouped(books, genre: \.genre, catalog: genres)
            all = sections.count > 1 || sections.first?.group != nil
                ? sections.map { ($0.title, $0.books) }
                : [("All Books", books)]
        } else {
            all = [("All Books", books)]
        }
        return all.enumerated().compactMap { shelfIndex, shelf -> Shelf? in
            let placed = shelf.books.enumerated()
                .map { PlacedBook(book: $0.element, position: $0.offset + shelfIndex * 5) }
                .filter { matches?.contains($0.book.id) ?? true }
            return placed.isEmpty ? nil : Shelf(title: shelf.title, books: placed)
        }
    }

    private var shownCount: Int { matches?.count ?? books.count }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Books")
                        .font(.system(size: 32, weight: .bold, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    Text(countText)
                        .font(.title3)
                        .foregroundStyle(Color.lampSecondaryText)
                }
                if isSearching, shownCount == 0 {
                    Text("No book's title, author or details match the search.")
                        .foregroundStyle(Color.lampSecondaryText)
                }
                if !isSearching, !continueReading.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        heading("Continue Reading", count: nil)
                        LazyVGrid(columns: continueColumns, alignment: .leading, spacing: 16) {
                            ForEach(continueReading) { entry in
                                continueCard(entry)
                            }
                        }
                    }
                }
                ForEach(shelves) { shelf in
                    VStack(alignment: .leading, spacing: 16) {
                        heading(shelf.title, count: shelf.books.count)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                            ForEach(shelf.books) { placed in
                                bookCard(placed.book, shelfPosition: placed.position)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 26)
            .padding(.bottom, 40)
            .frame(maxWidth: 1_180, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var countText: String {
        let all = books.count == 1 ? "1 book" : "\(books.count) books"
        return isSearching ? "\(shownCount) of \(all)" : all
    }

    private func heading(_ title: String, count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
            if let count {
                Text("\(count)")
                    .font(.title3)
                    .foregroundStyle(Color.lampSecondaryText)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func bookCard(_ book: LampBook, shelfPosition: Int) -> some View {
        Button {
            open(book.id)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                LibraryCover(
                    monogram: nil, title: book.title, seed: book.id,
                    width: Self.coverWidth, shelfPosition: shelfPosition
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.lampSecondaryText)
                            .lineLimit(1)
                    }
                    if begun.contains(book.id) {
                        Label("Reading", systemImage: "bookmark")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                }
                .frame(width: Self.coverWidth, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(book.title)
        .accessibilityLabel(book.title)
        .contextMenu { actions(book) }
    }

    private func continueCard(_ entry: BookContinueReadingEntry) -> some View {
        Button {
            open(entry.book.id)
        } label: {
            HStack(spacing: 14) {
                LibraryCover(monogram: nil, title: entry.book.title, seed: entry.book.id, width: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.book.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                    Label(entry.sectionTitle ?? "Resume reading", systemImage: "bookmark")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .lampCard(padding: 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Continue reading \(entry.book.title)")
        .contextMenu { actions(entry.book) }
    }
}

/// A section a link names in another book, with that book's sections as
/// read to find it, which the book then opens with.
private struct BookLinkedSection {
    let moduleID: String
    let sectionRowID: String
    let anchor: String?
    let sections: [LampBookSection]
}

/// The sections either side of the open one, in the contents list's order.
/// None without an open section: another book's sections stay until the
/// chosen one's are read.
struct BookSectionNeighbours {
    let previous: LampBookSection?
    let next: LampBookSection?

    init?(of id: String?, in sections: [LampBookSection], openBookID: String?) {
        guard let open = Self.section(id, in: sections, openBookID: openBookID) else { return nil }
        let ordered = BookSectionNode.tree(from: sections).flatMap(\.flattenedSections)
        let ids = ordered.map(\.id)
        func section(_ id: String?) -> LampBookSection? { id.flatMap { id in ordered.first { $0.id == id } } }
        previous = section(BookReaderNavigation.previousID(in: ids, currentID: open.id))
        next = section(BookReaderNavigation.nextID(in: ids, currentID: open.id))
    }

    static func section(_ id: String?, in sections: [LampBookSection], openBookID: String?) -> LampBookSection? {
        sections.first { $0.id == id && $0.moduleID == openBookID }
    }

    @MainActor var steps: CommandPaletteWindows.Host.Steps {
        .init(.section, .init(previous: previous != nil, next: next != nil))
    }
}

private struct BookSectionNode: Identifiable {
    let section: LampBookSection
    let children: [BookSectionNode]

    var id: String { section.id }
    var outlineChildren: [BookSectionNode]? { children.isEmpty ? nil : children }
    var flattenedSections: [LampBookSection] {
        [section] + children.flatMap(\.flattenedSections)
    }

    static func tree(from sections: [LampBookSection]) -> [BookSectionNode] {
        let knownIDs = Set(sections.map(\.id))
        let childrenByParent = Dictionary(grouping: sections) { $0.parentID }
        let roots = sections.filter { section in
            guard let parentID = section.parentID else { return true }
            return !knownIDs.contains(parentID)
        }

        func node(for section: LampBookSection, ancestors: Set<String>) -> BookSectionNode {
            guard !ancestors.contains(section.id) else {
                return BookSectionNode(section: section, children: [])
            }
            let nextAncestors = ancestors.union([section.id])
            let children = (childrenByParent[section.id] ?? [])
                .sorted { ($0.orderIndex, $0.title) < ($1.orderIndex, $1.title) }
                .map { node(for: $0, ancestors: nextAncestors) }
            return BookSectionNode(section: section, children: children)
        }

        return roots
            .sorted { ($0.orderIndex, $0.title) < ($1.orderIndex, $1.title) }
            .map { node(for: $0, ancestors: []) }
    }
}

@MainActor
private final class BookReadingPositionTracker: ObservableObject {
    private var store = LampBookReadingStateStore()
    private var moduleID: String?
    private var sectionID: String?
    /// The section's blocks, kept from `prepare` so that `flush` cannot be
    /// called without them. Taking them per flush instead would mean reading
    /// them from an optional `@State` at `onDisappear` — the ordinary way a
    /// position gets written — where an empty array would quietly save a
    /// position with no anchor.
    private var blocks: [BookReaderContentBlock] = []
    private var position = LampBookReadingPositionBuffer()
    private var isRestoring = false
    /// The book's recorded place as last read or written here, or nil where
    /// it isn't in this section. One recorded since by another window or
    /// device isn't taken up.
    private(set) var known: LampBookReadingPosition?
    private(set) var isPrepared = false

    var wasLeft = false
    /// Another place is recorded than the one shown, for the reader to go on
    /// from here or not: until the text is scrolled by hand, what comes into
    /// view, as when the window is resized, isn't read.
    private var waitsForReading = false

    /// Books is back in view, with this page as it was.
    func comeBack(in store: LampBookReadingStateStore, to moduleID: String) {
        if isPrepared, store.position(for: moduleID) != known { waitsForReading = true }
    }

    func scrolledByHand() {
        waitsForReading = false
        releaseLanding()
    }

    /// Whether a section left before it was ready has been read past since:
    /// the newer place is the one to open.
    func isOvertaken(in store: LampBookReadingStateStore, of moduleID: String) -> Bool {
        wasLeft && store.position(for: moduleID) != known
    }

    /// Notes the place the section was opened from, before it is ready.
    func open(at place: LampBookReadingPosition?) {
        if !isPrepared { known = place }
    }

    /// The block to open the section at: `landing`, where a link asked for
    /// one, or where the section was left.
    func prepare(
        moduleID: String,
        sectionID: String,
        blocks: [BookReaderContentBlock],
        landing: Int? = nil,
        isChosen: Bool,
        in store: LampBookReadingStateStore
    ) -> Int {
        self.store = store
        self.moduleID = moduleID
        self.sectionID = sectionID
        self.blocks = blocks
        isPrepared = true
        if let landing {
            land(at: landing)
            return landing
        }
        let savedPosition = store.position(for: moduleID)
        // The block to open at, which is not always the one recorded: a
        // rebuilt book renumbers its blocks, and the anchor is what finds the
        // paragraph again. The record itself is left as it was.
        let blockIndex = savedPosition?.sectionID == sectionID
            ? savedPosition?.blockIndex(in: blocks) ?? -1
            : -1
        position = LampBookReadingPositionBuffer(blockIndex: blockIndex)
        isRestoring = true

        // Nor over a place recorded elsewhere while this was made ready.
        if savedPosition == nil || isChosen && savedPosition == known && savedPosition?.sectionID != sectionID {
            store.save(
                position: LampBookReadingPosition(sectionID: sectionID, blockIndex: blockIndex),
                for: moduleID
            )
        }
        let recorded = store.position(for: moduleID)
        waitsForReading = recorded?.sectionID != sectionID
        known = waitsForReading ? nil : recorded
        return blockIndex
    }

    /// Where a link's block was scrolled to, taken as where the book is:
    /// left there unscrolled, it is where the book opens next, and the
    /// visibility the scroll itself reports is held off until
    /// `finishRestoring`, as a restored position's is.
    func land(at blockIndex: Int) {
        guard let moduleID, let sectionID else { return }
        position = LampBookReadingPositionBuffer(blockIndex: blockIndex)
        isRestoring = true
        waitsForReading = false
        store.save(
            position: LampBookReadingPosition(sectionID: sectionID, blockIndex: blockIndex, in: blocks),
            for: moduleID
        )
        known = store.position(for: moduleID)
    }

    func observe(visibleBlockIndices: [Int]) {
        guard !isRestoring, !waitsForReading else { return }
        position.observe(visibleBlockIndices: visibleBlockIndices)
    }

    func finishRestoring() {
        isRestoring = false
    }

    /// The block scrolled to on opening, kept in view as the section's
    /// pictures arrive (`BookLandingHold`). Here rather than in `@State`, so
    /// that a scroll by hand releasing it does not draw the reader again.
    private var landingHold = BookLandingHold()

    func hold(_ landing: BookAnchorLanding) {
        landingHold.hold(landing, at: Date())
    }

    func releaseLanding() {
        landingHold.release()
    }

    func heldLanding() -> BookAnchorLanding? {
        landingHold.landing(afterLayoutChangeAt: Date())
    }

    func flush() {
        guard let moduleID, let sectionID,
              let blockIndex = position.takeChangedBlockIndex() else { return }
        store.save(
            position: LampBookReadingPosition(
                sectionID: sectionID, blockIndex: blockIndex, in: blocks
            ),
            for: moduleID
        )
        known = store.position(for: moduleID)
    }
}

/// What a section's reader was made from.
private struct BookReaderIdentity: Hashable {
    let book: LampBook
    let sectionID: String
    let content: String

    /// The rest is a chapter long, and only compared.
    func hash(into hasher: inout Hasher) { hasher.combine(sectionID) }
}

private struct BookSectionReaderView: View {
    let book: LampBook
    let section: LampBookSection
    let previousSection: LampBookSection?
    let nextSection: LampBookSection?
    let isBookmarked: Bool
    let readingState: LampBookReadingStateStore
    let libraryRootURL: URL
    let openReference: (Int) -> Void
    let showBookInformation: () -> Void
    let toggleBookmark: () -> Void
    let selectSection: (LampBookSection) -> Void
    let prepared: @Sendable () async -> Void
    /// Told the place shown as the book's part of the Library goes out of
    /// view.
    let wasLeft: (LampBookReadingPosition?) -> Void
    /// Whether opening the section is itself a place to record.
    let isChosen: Bool
    /// Told that the book was read on elsewhere before this was ready, and
    /// answers whether it opens there instead.
    let wasOvertaken: () -> Bool
    /// A link's ask to show a block, taken by the reader of its section.
    @Binding var anchorRequest: BookAnchorRequest?

    @Environment(\.isPlaceShown) private var isPlaceShown
    @AppStorage("books.fontSize") private var fontSize = LampTextScale.bookText.defaultValue
    @AppStorage("books.lineSpacing") private var lineSpacing = LampTextScale.bookLineSpacing.defaultValue
    @AppStorage("books.typeface") private var typefaceRaw = ProseTypeface.readerDefault.rawValue
    @StateObject private var positionTracker = BookReadingPositionTracker()
    @State private var document: BookSectionReaderDocument?

    private var typeface: ProseTypeface {
        ProseTypeface(rawValue: typefaceRaw) ?? .readerDefault
    }

    private var typefaceBinding: Binding<ProseTypeface> {
        Binding(
            get: { typeface },
            set: { typefaceRaw = $0.rawValue }
        )
    }

    private var sectionURL: URL? {
        var components = URLComponents()
        components.scheme = "lampbible"
        components.host = "books"
        components.queryItems = [
            URLQueryItem(name: "module", value: book.id),
            URLQueryItem(name: "section", value: section.sectionID),
        ]
        return components.url
    }

    var body: some View {
        VStack(spacing: 0) {
            readerToolbar
            Divider()
            if let document {
                reader(document)
            } else {
                ProgressView("Preparing section…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.layoutDirection, book.textDirection == "rtl" ? .rightToLeft : .leftToRight)
        .overlay {
            ReaderNativeContextMenuAugmenter(
                entries: [],
                openLink: { _ in },
                showsLinkCursor: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: section.id) {
            let sectionID = section.id
            let moduleID = book.id
            let contentJSON = section.contentJSON
            let footnotesJSON = book.footnotesJSON
            let mediaJSON = book.mediaJSON
            let preparedDocument = await Task.detached(priority: .userInitiated) {
                BookSectionReaderDocument(
                    sectionID: sectionID,
                    moduleID: moduleID,
                    contentJSON: contentJSON,
                    footnotesJSON: footnotesJSON,
                    mediaJSON: mediaJSON
                )
            }.value
            await prepared()
            guard !Task.isCancelled else { return }
            document = preparedDocument
        }
        .onAppear { positionTracker.open(at: readingState.position(for: book.id)) }
        .onDisappear { positionTracker.flush() }
        .onPlaceShown { positionTracker.comeBack(in: readingState, to: book.id) }
        .onPlaceHidden {
            positionTracker.flush()
            positionTracker.wasLeft = true
            // None for a section shown, before it is ready, for want of the
            // one recorded.
            let isStandIn = !isChosen && !positionTracker.isPrepared && positionTracker.known?.sectionID != section.id
            wasLeft(isStandIn ? nil : positionTracker.known)
        }
    }

    private func reader(_ document: BookSectionReaderDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                BookSectionContent(
                    section: section, document: document, libraryRootURL: libraryRootURL,
                    fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface,
                    header: { sectionHeader }, footer: { chapterNavigation }
                )
                // The long-form reading colour: a hair softer than label
                // colour, which glared on charcoal over a whole chapter.
                // Links and original-language words keep their own colours.
                .foregroundStyle(Color.lampProse)
                // A reading measure that follows the type: about 65 to 70
                // characters a line at any size. A fixed 760pt was 95 to
                // 100 characters at the default size, long enough that the
                // eye lost its place on the return sweep. Centred in the
                // pane, as a page is.
                .frame(maxWidth: readingMeasure, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.bottom, 48)
                // Centred in the pane, as a page is.
                .frame(maxWidth: .infinity, alignment: .top)
                // A selection scope around the complete lazy document makes
                // SwiftUI's macOS SelectionOverlay repeatedly invalidate every
                // attributed-text row while scrolling. Sections containing
                // zero-height or complex blocks (notably tables) can turn that
                // feedback into an unbounded allocation loop.
            }
            .onScrollTargetVisibilityChange(idType: Int.self) { visibleBlockIndices in
                // Out of view nobody is reading: text laid out again there,
                // at another size, isn't a new place.
                if isPlaceShown { positionTracker.observe(visibleBlockIndices: visibleBlockIndices) }
            }
            .onScrollPhaseChange { _, newPhase in
                if newPhase.isUserDriven { positionTracker.scrolledByHand() }
                if newPhase == .idle {
                    positionTracker.flush()
                }
            }
            // A picture above the landing has been read and grown.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if let landing = positionTracker.heldLanding() { scroll(proxy, to: landing, holds: false) }
            }
            // Opening a section records it as where the book is, so one got
            // ready out of view waits to be seen.
            .placeTask(id: document.sectionID) {
                guard !positionTracker.isPrepared else { return }
                if positionTracker.isOvertaken(in: readingState, of: book.id), wasOvertaken() { return }
                // A link's block wins over where the section was left.
                let landing = takeLanding(document)
                let blockIndex = positionTracker.prepare(
                    moduleID: book.id,
                    sectionID: section.id,
                    blocks: document.decoded.blocks,
                    landing: landing?.blockIndex,
                    isChosen: isChosen,
                    in: readingState
                )
                await Task.yield()
                scroll(proxy, to: landing ?? BookAnchorLanding(blockIndex: blockIndex))
                await Task.yield()
                positionTracker.finishRestoring()
            }
            // A link to a block of the section already open.
            .onChange(of: anchorRequest) { _, _ in
                guard positionTracker.isPrepared, let landing = takeLanding(document) else { return }
                positionTracker.land(at: landing.blockIndex)
                scroll(proxy, to: landing)
                Task {
                    await Task.yield()
                    positionTracker.finishRestoring()
                }
            }
        }
    }

    /// Scrolls to `landing`, its block then the figure's child it names, and
    /// holds it there while the section's pictures arrive — from the first
    /// scroll only, so scrolling back does not stretch the hold.
    private func scroll(_ proxy: ScrollViewProxy, to landing: BookAnchorLanding, holds: Bool = true) {
        proxy.scrollTo(landing.blockIndex, anchor: .top)
        if let child = landing.child { proxy.scrollTo(child, anchor: .top) }
        if holds { positionTracker.hold(landing) }
    }

    /// Where this section's reader lands for the request waiting, which it
    /// takes; nil, and the request left, when it is for another section, or
    /// for this one as updated, whose own reader is about to replace this.
    private func takeLanding(_ document: BookSectionReaderDocument) -> BookAnchorLanding? {
        guard anchorRequest?.content == section.contentJSON, let landing = anchorRequest?.landing(
            inSection: section.id, blocks: document.decoded.blocks
        ) else { return nil }
        anchorRequest = nil
        return landing
    }

    private var readerToolbar: some View {
        HStack(spacing: 14) {
            Button("Previous Section", systemImage: "chevron.left") {
                if let previousSection { selectSection(previousSection) }
            }
            .labelStyle(.iconOnly)
            .disabled(previousSection == nil)

            Button("Next Section", systemImage: "chevron.right") {
                if let nextSection { selectSection(nextSection) }
            }
            .buttonStyle(.lampSecondary)
            .controlSize(.small)
            .labelStyle(.iconOnly)
            .disabled(nextSection == nil)

            Spacer()
            RequestStudyPinButton(item: section.bookPin)
            Button(
                isBookmarked ? "Remove Bookmark" : "Bookmark Section",
                systemImage: isBookmarked ? "bookmark.fill" : "bookmark"
            ) {
                toggleBookmark()
            }
            .labelStyle(.iconOnly)
            .help(isBookmarked ? "Remove this section's bookmark" : "Bookmark this section")

            if let sectionURL {
                ShareLink(item: sectionURL) {
                    Label("Share Section", systemImage: "square.and.arrow.up")
                }
                .labelStyle(.iconOnly)
                .help("Share a link to this book section")
            }

            TextSizeMenu(
                fontSize: $fontSize,
                lineSpacing: $lineSpacing,
                typeface: typefaceBinding,
                defaultTypeface: .readerDefault,
                fontScale: .bookText,
                lineSpacingScale: .bookLineSpacing,
                help: "Choose the book typeface, text size, and line spacing",
                isInViewMenu: true
            )

            Button("Book Information", systemImage: "info.circle", action: showBookInformation)
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        // A size up and a shade darker than borderless buttons draw by
        // default, which left these small and faint enough to miss.
        .font(.system(size: 14.5))
        .foregroundStyle(.primary.opacity(0.78))
        .padding(.horizontal, 14)
        .frame(height: 42)
        .modifier(OffersPin(item: section.bookPin))
    }

    /// About 32 ems: 60 to 70 characters of a book face.
    private var readingMeasure: CGFloat {
        CGFloat(min(max(fontSize * 32, 440), 800))
    }

    /// "Chapter 2" over the title, rather than a bare "2" that read as a
    /// stray page number.
    private var sectionEyebrow: String? {
        guard let number = section.number?.trimmingCharacters(in: .whitespaces),
              !number.isEmpty else { return nil }
        let isNumeral = number.allSatisfy { $0.isNumber }
        switch section.type {
        case "chapter" where isNumeral: return "Chapter \(number)"
        case "part" where isNumeral: return "Part \(number)"
        case "appendix": return "Appendix \(number)"
        default: return number
        }
    }

    private var sectionHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let sectionEyebrow {
                Text(sectionEyebrow.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Color.lampSecondaryText)
            }
            Text(section.title)
                .font(.system(size: max(fontSize * 1.8, 30), weight: .bold, design: typeface.design))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = section.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: max(fontSize * 1.15, 18), design: typeface.design))
                    .foregroundStyle(.secondary)
            }

            if !section.keyScriptures.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(section.keyScriptures) { link in
                            Button(link.displayDescription) {
                                openReference(link.startReference)
                            }
                            .buttonStyle(.lampSecondary)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.top, 3)
            }
        }
        // Inside the header rather than round the column: opening a section
        // scrolls the header to the top, and space outside it was scrolled
        // away, which left the title jammed under the toolbar.
        .padding(.top, 36)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chapterNavigation: some View {
        HStack(spacing: 12) {
            if let previousSection {
                Button {
                    selectSection(previousSection)
                } label: {
                    navigationLabel(
                        eyebrow: "Previous",
                        title: previousSection.title,
                        systemImage: "chevron.left",
                        placesIconAfterText: false
                    )
                }
            }
            Spacer(minLength: 12)
            if let nextSection {
                Button {
                    selectSection(nextSection)
                } label: {
                    navigationLabel(
                        eyebrow: "Next",
                        title: nextSection.title,
                        systemImage: "chevron.right",
                        placesIconAfterText: true
                    )
                }
            }
        }
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .padding(.top, 24)
    }

    private func navigationLabel(
        eyebrow: String,
        title: String,
        systemImage: String,
        placesIconAfterText: Bool
    ) -> some View {
        HStack(spacing: 8) {
            if !placesIconAfterText {
                Image(systemName: systemImage)
            }
            VStack(alignment: eyebrow == "Next" ? .trailing : .leading, spacing: 2) {
                Text(eyebrow).font(.caption).foregroundStyle(.secondary)
                Text(title).lineLimit(1)
            }
            if placesIconAfterText {
                Image(systemName: systemImage)
            }
        }
        .frame(maxWidth: 260)
    }
}

/// The section's blocks, notes and pictures share one rendering in Books and the study pane.
struct BookSectionContent<Header: View, Footer: View>: View {
    let section: LampBookSection
    let document: BookSectionReaderDocument
    let libraryRootURL: URL
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer
    @State private var showsFootnotes = false
    @State private var selectedFootnote: BookReaderFootnote?
    @State private var presentedImage: PresentedBookImage?

    var body: some View {
        // Book sections are modest in size, while tables can change a
        // block's estimated height substantially as they enter the
        // viewport. A LazyVStack repeatedly re-estimates those heights
        // on macOS and can get stuck in a layout loop at a table edge.
        VStack(alignment: .leading, spacing: 18) {
            header().id(-1)
            if document.decoded.blocks.isEmpty {
                if section.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(
                        "No Text in This Section",
                        systemImage: "rectangle.stack",
                        description: Text("Choose one of its sub-sections from the contents.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    Text(LampBidiNumbers.holdingLeftToRight(section.content))
                        .font(.system(size: fontSize, design: typeface.design))
                        .lineSpacing(lineSpacing)
                        .id(0)
                }
            } else {
                ForEach(document.decoded.blocks.indices, id: \.self) { index in
                    BookContentBlockView(
                        block: document.decoded.blocks[index],
                        document: document,
                        moduleID: document.moduleID,
                        libraryRootURL: libraryRootURL,
                        fontSize: fontSize,
                        lineSpacing: lineSpacing,
                        typeface: typeface,
                        selectFootnote: { selectedFootnote = $0 },
                        presentImage: { image, caption in
                            presentedImage = PresentedBookImage(
                                image: image,
                                caption: caption
                            )
                        }
                    )
                    .environment(\.bookAnchorBlockIndex, index)
                    .id(index)
                }
            }

            if document.decoded.discardedBlockCount > 0 {
                Label(
                    "\(document.decoded.discardedBlockCount) unsupported content \(document.decoded.discardedBlockCount == 1 ? "block was" : "blocks were") skipped.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            }

            if !document.referencedFootnotes.isEmpty {
                Divider().padding(.top, 12)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        showsFootnotes.toggle()
                    } label: {
                        HStack(spacing: 7) {
                            Image(
                                systemName: showsFootnotes
                                    ? "chevron.down"
                                    : "chevron.right"
                            )
                            .font(.caption.weight(.semibold))
                            .frame(width: 12)
                            Text("Footnotes")
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .pointingHandCursor()
                    .accessibilityValue(showsFootnotes ? "Expanded" : "Collapsed")

                    if showsFootnotes {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(document.referencedFootnotes) { footnote in
                                let number = document.number(for: footnote.id)
                                HStack(alignment: .top, spacing: 8) {
                                    Text(number.map { "\($0)." } ?? "•")
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    BookInlineText(
                                        attributedText: document.attributedText(
                                            for: footnote.content.annotatedText
                                        ),
                                        footnotes: document.footnotes,
                                        selectFootnote: { selectedFootnote = $0 }
                                    )
                                }
                                .bookFont(
                                    size: max(fontSize - 2, 11),
                                    design: typeface.design
                                )
                                .lineSpacing(lineSpacing)
                            }
                        }
                        .padding(.top, 10)
                    }
                }
                .font(.headline)
            }
            footer()
        }
        .scrollTargetLayout()
        .sheet(item: $selectedFootnote) { footnote in
            BookFootnoteSheet(
                footnote: footnote,
                number: document.number(for: footnote.id),
                document: document,
                fontSize: fontSize,
                typeface: typeface,
                selectFootnote: { selectedFootnote = $0 }
            )
        }
        .sheet(item: $presentedImage) { $0 }
    }
}

private struct BookPointingHandCursorModifier: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                guard hovering != isHovering else { return }
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
                isHovering = hovering
            }
            .onDisappear {
                guard isHovering else { return }
                NSCursor.pop()
                isHovering = false
            }
    }
}

private extension View {
    func pointingHandCursor() -> some View {
        modifier(BookPointingHandCursorModifier())
    }
}

private struct BookFootnoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let footnote: BookReaderFootnote
    let number: Int?
    let document: BookSectionReaderDocument
    let fontSize: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(number.map { "Footnote \($0)" } ?? "Footnote")
                    .font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
            }
            BookInlineText(
                attributedText: document.attributedText(for: footnote.content.annotatedText),
                footnotes: document.footnotes,
                selectFootnote: selectFootnote
            )
            .bookFont(size: fontSize, design: typeface.design)
            .lineSpacing(5)
            .textSelection(.enabled)
            Spacer()
        }
        .padding(24)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 240)
    }
}

private struct BookManagementModifier: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    @Binding var bookInformation: BookInformationRequest?
    @Binding var bookToRemove: LampInstalledModule?
    let books: [LampBook]
    let openBookID: String?
    let openBookSectionCount: Int?
    let libraryRootURL: URL
    let removableModule: (String) -> LampInstalledModule?
    let remove: (LampInstalledModule) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $bookInformation) { request in
                if let book = books.first(where: { $0.id == request.id }) {
                    BookInformationView(
                        book: book,
                        // The open book's sections are loaded; another's are
                        // counted when its sheet opens.
                        sectionCount: book.id == openBookID ? openBookSectionCount : nil,
                        media: BookReaderJSON.decodeMedia(book.mediaJSON),
                        libraryRootURL: libraryRootURL,
                        remove: removableModule(book.id).map { module in { remove(module) } }
                    )
                    .environmentObject(model)
                }
            }
            .confirmationDialog(
                "Remove Book?",
                isPresented: Binding(
                    get: { bookToRemove != nil },
                    set: { if !$0 { bookToRemove = nil } }
                ),
                presenting: bookToRemove
            ) { module in
                Button("Remove \(module.name)", role: .destructive) {
                    remove(module)
                    bookToRemove = nil
                }
            } message: { module in
                Text(BookRemoval.message(for: module.name))
            }
    }
}

private struct BookInformationRequest: Identifiable {
    let id: String
}

/// What removing a book says, from the Books view and its information sheet.
private enum BookRemoval {
    // As Modules says it: `LibraryModel.remove(_:)` records the removal for
    // sync, which is what carries it to the other devices.
    static func message(for name: String) -> String {
        "This removes \(name) from your library — from this Mac, and from your other devices the next time they sync. Your original .lamp file is not affected."
    }
}

private struct BookInformationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: LibraryModel
    let book: LampBook
    /// Nil when the book's sections are not loaded; the sheet counts them.
    let sectionCount: Int?
    let media: [BookReaderMedia]
    let libraryRootURL: URL
    /// Removes the book; nil for one that came with Lamp.
    let remove: (() -> Void)?
    @State private var countedSections: Int?
    @State private var confirmsRemoval = false

    private var cover: BookReaderMedia? {
        guard let coverMediaID = book.coverMediaID else { return nil }
        return media.first { $0.id == coverMediaID && $0.type == "image" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 22) {
                    coverView
                    VStack(alignment: .leading, spacing: 8) {
                        Text(book.title).font(.largeTitle.bold())
                        if let subtitle = nonempty(book.subtitle) {
                            Text(subtitle).font(.title3).foregroundStyle(.secondary)
                        }
                        if let author = nonempty(book.author) {
                            Text("by \(author)").font(.headline)
                        }
                        if let description = nonempty(book.description) {
                            Text(description).lineSpacing(4).padding(.top, 6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                    metadataRow("Editor", book.editor)
                    metadataRow("Publisher", book.publisher)
                    metadataRow("Year", book.year.map(String.init))
                    metadataRow("Edition", book.edition)
                    metadataRow("ISBN", book.isbn)
                    metadataRow("Language", book.language)
                    metadataRow("Version", book.version)
                    metadataRow("Sections", (sectionCount ?? countedSections).map(String.init))
                    metadataRow("Media", String(media.count))
                    metadataRow("Created", book.created?.formatted(date: .long, time: .omitted))
                    metadataRow("Last Updated", book.lastModified?.formatted(date: .long, time: .omitted))
                    metadataRow("Editable", book.isEditable ? "Yes" : "No")
                    metadataRow("Copyright", book.copyright)
                    metadataRow("License", book.license)
                }

                if !book.tags.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tags").font(.headline)
                        WrappingRow(spacing: 6) {
                            ForEach(book.tags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                }
            }
            .padding(28)
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 520)
        .task(id: book.id) {
            guard sectionCount == nil else { return }
            countedSections = try? await model.library.bookSections(moduleID: book.id).count
        }
        .toolbar {
            if remove != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Remove Book…", role: .destructive) { confirmsRemoval = true }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .confirmationDialog("Remove Book?", isPresented: $confirmsRemoval) {
            Button("Remove \(book.title)", role: .destructive) {
                remove?()
                dismiss()
            }
        } message: {
            Text(BookRemoval.message(for: book.title))
        }
    }

    @ViewBuilder
    private var coverView: some View {
        if let cover,
           let url = LampBookMediaFiles.url(
            for: cover.filename,
            in: LampBookMediaFiles.libraryFolders(libraryRootURL: libraryRootURL, moduleID: book.id)
           ) {
            BookImageView(url: url, alt: cover.alt, caption: "") { _, _ in }
                .frame(width: 180, height: 250)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        } else {
            // The same cloth the book wears on the shelf and in the list.
            LibraryCover(monogram: nil, title: book.title, seed: book.id, width: 180)
        }
    }

    @ViewBuilder
    private func metadataRow(_ label: String, _ value: String?) -> some View {
        if let value = nonempty(value) {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
        }
    }

    private func nonempty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

struct PresentedBookImage: Identifiable, View {
    let id = UUID()
    let image: NSImage
    let caption: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            // A sheet with nothing to press is a sheet nobody can leave:
            // this one had no Done and no key to close it, so opening a
            // picture meant being stuck with it.
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
            }
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
            if !caption.isEmpty {
                Text(caption).font(.headline)
            }
        }
        .padding(24)
        .frame(minWidth: 780, minHeight: 600)
    }
}

extension EnvironmentValues {
    /// The index of the section's block being drawn, which a figure keys
    /// its children's scroll ids by (`BookAnchorChildScrollID`); nil outside
    /// a section's own blocks.
    @Entry var bookAnchorBlockIndex: Int? = nil
    /// Where a figure drawn by a host with no scroll view reports each
    /// child's top, in the host's coordinate space (`BookFigureChildTop`),
    /// so the host can scroll to one; nil in a book's own section.
    @Entry var bookFigureChildTop: (@MainActor (_ child: Int, _ top: CGFloat) -> Void)? = nil
}

/// The coordinate space a figure's children report their tops in.
enum BookFigureChildTop {
    static let space = "bookFigureChildTop"
}
