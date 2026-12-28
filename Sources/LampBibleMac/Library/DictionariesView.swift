import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// The index consumes one source at a time. Keep just that file open, including
/// when several consecutive sources share the bundle.
private actor DictionaryPages {
    typealias Reader = LampDictionaryReader
    private let files: [LampExactID: URL]
    private struct Connection {
        let url: URL
        let articles: @Sendable (Reader.Module, Reader.BrowseCursor?) throws -> Reader.BrowsePage
        let entries: @Sendable (Reader.Module, Reader.EntryCursor?) throws -> Reader.EntryPage
    }
    private var current: Connection?

    init(files: [LampExactID: URL]) { self.files = files }

    private func connection(_ source: LampDictionarySource) throws -> Connection {
        try Task.checkCancellation()
        guard let url = files[source.id] else { throw CocoaError(.fileNoSuchFile) }
        if let current, current.url == url { return current }
        guard let queue = try LampLibrary.openSearchDatabase(at: url) else { throw CocoaError(.fileNoSuchFile) }
        let connection = Connection(url: url, articles: { module, cursor in
            try queue.read { try Reader.articles(in: $0, module: module, after: cursor, limit: 200) }
        }, entries: { module, cursor in
            try queue.read { try Reader.entries(in: $0, module: module, after: cursor, limit: 200) }
        })
        current = connection
        return connection
    }

    private func module(_ source: LampDictionarySource) -> Reader.Module {
        Reader.Module(id: source.moduleID, name: source.name, isHeadword: source.kind == .dictionary)
    }

    func articles(_ source: LampDictionarySource, _ cursor: Reader.BrowseCursor?) throws -> Reader.BrowsePage {
        try connection(source).articles(module(source), cursor)
    }

    func entries(_ source: LampDictionarySource, _ cursor: Reader.EntryCursor?) throws -> Reader.EntryPage {
        try connection(source).entries(module(source), cursor)
    }
}

struct DictionaryCatalog: Sendable {
    let shelf: LampDictionaryShelf
    let files: [LampExactID: URL]
    let bibleDictionaryIDs: Set<LampExactID>

    // Pins and the shelf share the bounded index for this inventory. Following
    // a link needs one headword, not another scan of every dictionary file.
    private let merged = MergedIndex()
    actor MergedIndex {
        private var cached: LampDictionaryIndex?
        private var loading: Task<LampDictionaryIndex, Error>?

        func read(_ load: @escaping @Sendable () async throws -> LampDictionaryIndex) -> Task<LampDictionaryIndex, Error> {
            if let cached { return Task { cached } }
            if let loading { return loading }
            let task = Task {
                defer { loading = nil }
                let result = try await load()
                cached = result
                return result
            }
            loading = task
            return task
        }
    }

    init(_ sources: [(source: LampDictionarySource, url: URL)], hidden: Set<LampExactID>) {
        shelf = LampDictionaryShelf(sources.map(\.source), hidden: hidden)
        // A link can open a hidden source outside the shelf's visible scope.
        bibleDictionaryIDs = Set(sources.compactMap { $0.source.kind == .dictionary ? $0.source.id : nil })
        files = Dictionary(sources.map { ($0.source.id, $0.url) }, uniquingKeysWith: { first, _ in first })
    }

    func lexicons(in modules: [LampInstalledModule]) -> [LampInstalledModule] {
        let ids = Set(shelf.lexicons.map(\.id))
        return modules.filter { ids.contains(LampExactID($0.id)) }
    }

    func load(_ scope: LampDictionaryShelf.Scope) async throws -> DictionaryListing {
        let pages = DictionaryPages(files: files)
        if let lexicon = shelf.lexicons.first(where: { scope == .source($0.id) }) {
            var list = LampDictionaryEntryList()
            while list.hasMore {
                try Task.checkCancellation()
                list.append(try await pages.entries(lexicon, list.next))
            }
            return .lexicon(list)
        }
        let sources = shelf.dictionaries.filter { scope == .allDictionaries || scope == .source($0.id) }
        let load: @Sendable () async throws -> LampDictionaryIndex = {
            try await LampDictionaryIndex.load(sources, entries: { source, cursor in
                try await pages.entries(source, cursor)
            }, page: { source, cursor in
                try await pages.articles(source, cursor)
            })
        }
        if scope != .allDictionaries { return .dictionaries(try await load()) }
        let result = try await merged.read(load).value
        try Task.checkCancellation()
        return .dictionaries(result)
    }
}

struct DictionarySourceLabel {
    let title: String
    var prompt: String { "Search \(title)" }

    init(source: LampDictionarySource?, modules: [LampInstalledModule]) {
        guard let source else {
            title = "All Dictionaries"
            return
        }
        let abbreviation = modules.first { $0.kind == .dictionary && LampExactID($0.id) == source.id }?
            .abbreviation?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let abbreviation, !abbreviation.isEmpty {
            title = abbreviation
        } else {
            title = source.name
        }
    }
}

struct DictionaryIndexItem: Identifiable {
    static let rowHeight: CGFloat = 16
    let id: Int
    let label: String
    let range: String

    private init(_ letters: [String], from start: Int, through end: Int) {
        id = start
        label = start == end ? letters[start] : "•"
        range = start == end ? letters[start] : "\(letters[start])–\(letters[end])"
    }

    static func fitted(_ letters: [String], height: CGFloat) -> [Self] {
        let capacity = Int(min(CGFloat(letters.count), max(0, height) / rowHeight))
        guard capacity >= 2 || capacity == letters.count else { return [] }
        if capacity == 2 {
            return [Self(letters, from: 0, through: 0),
                    Self(letters, from: letters.count - 1, through: letters.count - 1)]
        }

        // Only interior odd slots can collapse, so two bullets never touch.
        // Spread the extra headings evenly across those slots.
        let slots = (capacity - 1) / 2
        let extra = letters.count - capacity
        var offset = 0
        return (0..<capacity).map { row in
            let start = row + offset
            if row % 2 == 1, row < capacity - 1 {
                offset = ((row / 2 + 1) * extra + slots / 2) / slots
            }
            return Self(letters, from: start, through: row + offset)
        }
    }
}

enum DictionaryListing: Sendable {
    case dictionaries(LampDictionaryIndex)
    case lexicon(LampDictionaryEntryList)

    struct Row: Identifiable, Sendable {
        let title: String
        let words: [LampDictionaryIndex.Headword]
        var id: DictionaryArticlePlace { words[0].place }

        private(set) var selectedIndex = 0
        var selected: LampDictionaryIndex.Headword { words[selectedIndex] }

        func adjacentEntry(_ step: Int) -> DictionaryArticlePlace? {
            let index = selectedIndex + step
            return words.indices.contains(index) ? words[index].place : nil
        }

        /// The row with the entry beside the chosen one chosen, as its chips stand.
        func stepped(forward: Bool) -> Self? {
            adjacentEntry(forward ? 1 : -1).flatMap(selecting)
        }

        var ends: LampMenuContext.Ends {
            .init(previous: adjacentEntry(-1) != nil, next: adjacentEntry(1) != nil)
        }

        func selecting(_ place: DictionaryArticlePlace) -> Self? {
            guard let index = words.firstIndex(where: { $0.place.sameEntry(as: place) }) else { return nil }
            var row = self
            row.selectedIndex = index
            return row
        }
    }

    struct Group: Identifiable, Sendable {
        let id: Int
        let block: LampDictionaryReader.EntryBlock?
        let letter: String
        let rows: [Row]
        var startsBlock = false
    }

    static func selection(in groups: [Group], current: Row?, linked: DictionaryArticlePlace?,
                          saved: DictionaryArticlePlace?) -> (row: Row?, group: Int?) {
        if let place = linked ?? current?.selected.place ?? saved {
            for group in groups {
                for row in group.rows {
                    if let match = row.selecting(place) { return (match, group.id) }
                }
            }
        }
        // Filtering can hide the open article. Keep its detail without scrolling to another row.
        if let current { return (current, nil) }
        return (groups.first?.rows.first, groups.first?.id)
    }

    func groups(matching filter: String) async throws -> [Group] {
        try Task.checkCancellation()
        switch self {
        case .dictionaries(let index):
            return try index.sections(matching: filter).enumerated().compactMap { offset, section in
                let rows = try section.entries.map { entry -> Row in
                    try Task.checkCancellation()
                    return Row(title: entry.title, words: entry.headwords)
                }
                return rows.isEmpty ? nil : Group(id: offset, block: nil, letter: section.id, rows: rows)
            }
        case .lexicon(let list):
            let needle = LampDictionaryIndex.folded(filter)
            var previous: LampDictionaryReader.EntryBlock?
            return try list.sections.enumerated().compactMap { offset, section in
                let rows = try section.entries.compactMap { word -> Row? in
                    try Task.checkCancellation()
                    guard needle.isEmpty || LampDictionaryIndex.folded(word.key).contains(needle)
                            || LampDictionaryIndex.folded(word.title).contains(needle) else { return nil }
                    return Row(title: word.title, words: [word])
                }
                guard !rows.isEmpty else { return nil }
                defer { previous = section.block }
                return Group(id: offset, block: section.block, letter: section.letter, rows: rows,
                             startsBlock: section.block != previous)
            }
        }
    }
}

extension LampDictionaryIndex.Headword {
    var place: DictionaryArticlePlace { DictionaryArticlePlace(moduleID: moduleID, key: key) }
}

@MainActor @Observable
final class DictionaryBrowser {
    typealias Scope = LampDictionaryShelf.Scope

    struct Inventory: Equatable {
        let revisions: [DictionaryBrowseKey]
        let hidden: Set<LampExactID>

        init(revisions: [DictionaryBrowseKey], hidden: Set<LampExactID>) {
            self.revisions = revisions
            self.hidden = hidden.intersection(revisions.map(\.moduleID))
        }
    }

    struct Source: Equatable {
        let inventory: Inventory
        let scope: Scope
    }

    struct Query: Equatable {
        let source: Source
        let filter: LampExactID
        var scope: Scope { source.scope }
    }

    struct Link {
        private let page: DictionaryArticlePage
        let scope: Scope?

        // A different window can change the stored source. Only that
        // change, not a difference between the source and the link's id,
        // should take the linked article down.
        func page(in current: Scope?) -> DictionaryArticlePage? {
            scope == current ? page : nil
        }

        init(_ page: DictionaryArticlePage, current: Scope?, shelf: LampDictionaryShelf) {
            self.page = page
            let id = page.place.moduleID
            let target = Scope.source(id)
            // All already includes visible Bible dictionaries. An unlisted
            // module has no source to switch to, but its page is still readable.
            if current == .allDictionaries && shelf.dictionaries.contains(where: { $0.id == id }) {
                scope = current
            } else {
                scope = shelf.resolved(target) == target ? target : current
            }
        }
    }

    private(set) var catalog: DictionaryCatalog?
    private(set) var inventory: Inventory?
    private(set) var groups: [DictionaryListing.Group] = []
    private(set) var displayed: Query?
    private(set) var error: String?
    private(set) var notice: String?
    private var generation = 0
    private var cached: (source: Source, listing: DictionaryListing)?

    func ready(_ query: Query?) -> Query? {
        cached?.source == query?.source ? query : nil
    }

    func showing(_ query: Query?) -> Bool {
        guard let query else { return false }
        return displayed?.source == query.source
    }

    func refresh(_ inventory: Inventory, model: LibraryModel) async {
        guard inventory != self.inventory else { return }
        generation += 1
        let request = generation
        catalog = nil
        self.inventory = nil
        clearListing()
        do {
            let result = try await model.dictionaryCatalog(for: inventory)
            guard !Task.isCancelled, request == generation else { return }
            catalog = result
            self.inventory = inventory
        } catch {
            guard !Task.isCancelled, request == generation else { return }
            self.error = error.localizedDescription
        }
    }

    private func clearListing() {
        cached = nil
        displayed = nil
        groups = []
        error = nil
        notice = nil
    }

    func resolved(_ stored: String) -> Scope? {
        catalog?.shelf.resolved(Scope(stored: stored))
    }

    func prepare(_ source: Source, load: (Scope) async throws -> DictionaryListing) async {
        guard cached?.source != source else { return }
        generation += 1
        let request = generation
        clearListing()
        do {
            let listing = try await load(source.scope)
            guard request == generation, !Task.isCancelled else { return }
            if case .dictionaries(let index) = listing {
                if index.isTruncated { notice = "Showing the first part of this index." }
                else if !index.unreadable.isEmpty { notice = "Some dictionaries couldn’t be read." }
            }
            cached = (source, listing)
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func apply(_ query: Query) async {
        guard let cached, cached.source == query.source else { return }
        generation += 1
        let request = generation
        do {
            let matches = try await cached.listing.groups(matching: query.filter.string)
            guard request == generation, !Task.isCancelled else { return }
            groups = matches
            displayed = query
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct DictionariesView: View {
    let browser: DictionaryBrowser
    @Binding var requestedArticle: DictionaryArticlePage?
    let search: (SearchTab) -> Void
    let pinBesideReader: (LampPinnedItem) -> Void
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("dictionaries.scope") private var stored = ""
    @AppStorage("dictionaries.article") private var lastArticle = ""
    @State private var filter = ""
    @State private var searchText = ""
    @State private var selection: DictionaryListing.Row?
    @State private var link: DictionaryBrowser.Link?
    private var linkedPage: DictionaryArticlePage? { link?.page(in: query?.scope) }
    private struct RowTarget: Hashable {
        let group: Int
        let place: DictionaryArticlePlace
    }

    @State private var scrollTarget: RowTarget?
    @State private var topGroup: Int?

    private var inventory: DictionaryBrowser.Inventory { model.dictionaryInventory }

    private var query: DictionaryBrowser.Query? {
        guard browser.inventory == inventory, let scope = browser.resolved(stored) else { return nil }
        return .init(source: .init(inventory: inventory, scope: scope), filter: LampExactID(filter))
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 10) {
                if let shelf = browser.catalog?.shelf, let scope = query?.scope {
                    sourceMenu(shelf, scope: scope)
                    TextField("Filter entries", text: $filter)
                        .textFieldStyle(.roundedBorder)
                    if let notice = browser.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                }
                if let error = browser.error {
                    Text(error).foregroundStyle(.secondary)
                } else if browser.inventory == inventory && query == nil {
                    Text("No dictionaries or lexicons installed.").foregroundStyle(.secondary)
                } else if browser.showing(query) {
                    if browser.groups.isEmpty {
                        Text("No matching entries").foregroundStyle(.secondary)
                    } else {
                        entryList
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(minWidth: 210, idealWidth: 285, maxWidth: 320, maxHeight: .infinity, alignment: .top)
            .background(Color.lampSidebarTint)

            if let selection = shownEntry {
                DictionaryEntryDetail(row: selection, linkedPage: linkedPage, catalog: browser.catalog,
                                      choose: choose, pinBesideReader: pinBesideReader)
                    .id(selection.id)
            } else {
                ContentUnavailableView("Choose an Entry", systemImage: "character.book.closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .placeChrome {
            $0.navigationTitle(LampLibraryPlace.dictionaries.displayName)
                .searchable(text: $searchText, placement: .toolbar, prompt: sourceLabel.prompt)
                .onSubmit(of: .search) {
                    let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let scope = query?.scope, !text.isEmpty else { return }
                    search(SearchTab(query: text, dictionaryScope: scope))
                }
        }
        .modifier(entrySteps)
        .task(id: inventory) { [inventory] in
            guard !Task.isCancelled, inventory == self.inventory else { return }
            await browser.refresh(inventory, model: model)
        }
        .onChange(of: inventory) { _, _ in link = nil }
        .onChange(of: requestedArticle?.place, initial: true) { _, _ in followRequest() }
        .onChange(of: browser.inventory) { _, _ in followRequest() }
        .task(id: query?.source) { [source = query?.source] in
            guard !Task.isCancelled, let source, source == query?.source, let catalog = browser.catalog else { return }
            if link?.scope != source.scope { link = nil }
            if !LampExactID.same(stored, source.scope.stored) { stored = source.scope.stored }
            await browser.prepare(source, load: catalog.load)
        }
        .task(id: browser.ready(query)) { [ready = browser.ready(query)] in
            guard !Task.isCancelled, let ready, ready == query else { return }
            let sameSource = browser.showing(ready)
            await browser.apply(ready)
            guard !Task.isCancelled, browser.displayed == ready, ready == query else { return }
            selectRow(keepingCurrent: sameSource)
        }
    }

    private var shownEntry: DictionaryListing.Row? {
        linkedPage != nil || browser.showing(query) ? selection : nil
    }

    /// Go's step pair, by the entries that the headword's chips show.
    private var entrySteps: TakesSteps {
        TakesSteps(steps: .init(.entry, shownEntry?.ends ?? .init())) { forward in
            if let next = shownEntry?.stepped(forward: forward) { choose(next) }
        }
    }

    private func followRequest() {
        guard let page = requestedArticle, browser.inventory == inventory, let shelf = browser.catalog?.shelf else { return }
        requestedArticle = nil
        let destination = DictionaryBrowser.Link(page, current: query?.scope, shelf: shelf)
        link = destination
        // A link can name an entry outside a truncated or hidden index.
        selection = DictionaryListing.Row(title: page.title, words: [
            .init(moduleID: page.entry.moduleID, key: page.entry.key, title: page.title)
        ])
        filter = ""
        if let scope = destination.scope, scope != query?.scope { stored = scope.stored }
        lastArticle = page.place.link.placeURL?.absoluteString ?? ""
        if let query, browser.displayed == query { selectRow() }
    }

    private var sourceLabel: DictionarySourceLabel {
        guard let shelf = browser.catalog?.shelf, let scope = query?.scope else {
            return DictionarySourceLabel(source: nil, modules: [])
        }
        let source = (shelf.dictionaries + shelf.lexicons).first { scope == .source($0.id) }
        return DictionarySourceLabel(source: source, modules: model.modules)
    }

    private func sourceMenu(_ shelf: LampDictionaryShelf, scope: LampDictionaryShelf.Scope) -> some View {
        Menu(sourceLabel.title) {
            Picker("Source", selection: Binding(get: { scope }, set: { choice in
                link = nil
                stored = choice.stored
                filter = ""
            })) {
                if !shelf.dictionaries.isEmpty {
                    Text("All Dictionaries").tag(LampDictionaryShelf.Scope.allDictionaries)
                    Section("Bible Dictionaries") {
                        ForEach(shelf.dictionaries) { Text($0.name).tag(LampDictionaryShelf.Scope.source($0.id)) }
                    }
                }
                if !shelf.lexicons.isEmpty {
                    Section("Lexicons") {
                        ForEach(shelf.lexicons) { Text($0.name).tag(LampDictionaryShelf.Scope.source($0.id)) }
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Source, \(sourceLabel.title)")
    }

    private var isLexicon: Bool {
        guard let scope = browser.displayed?.scope else { return false }
        return browser.catalog?.shelf.lexicons.contains { scope == .source($0.id) } == true
    }

    private func selectRow(keepingCurrent: Bool = true) {
        let saved = URL(string: lastArticle)
            .flatMap { LampApplicationLink(url: $0) }.flatMap(DictionaryArticlePlace.init(link:))
        let result = DictionaryListing.selection(
            in: browser.groups, current: keepingCurrent || linkedPage != nil ? selection : nil,
            linked: linkedPage?.place, saved: saved
        )
        selection = result.row
        if let group = result.group, let row = result.row {
            scrollTarget = RowTarget(group: group, place: row.id)
        }
    }

    private func choose(_ row: DictionaryListing.Row) {
        link = nil
        selection = row
        lastArticle = row.selected.place.link.placeURL?.absoluteString ?? ""
    }

    private func entryButton(_ row: DictionaryListing.Row) -> some View {
        Button { choose(row) } label: {
            HStack(spacing: 8) {
                if isLexicon {
                    Text(row.id.key.string).monospacedDigit()
                        .foregroundStyle(Color.lampOriginalLanguage)
                }
                if isLexicon || UnifiedSearchView.isOriginalLanguage(row.title) {
                    Text(row.title).font(.system(size: 19, design: .serif))
                        .foregroundStyle(Color.lampOriginalLanguage)
                } else {
                    Text(row.title)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selection?.id == row.id {
                    RoundedRectangle(cornerRadius: 6).fill(Color.lampSelectionFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection?.id == row.id ? .isSelected : [])
    }

    private var entryList: some View {
        let starts = browser.groups.filter(\.startsBlock)
        let current = starts.last { $0.id <= (topGroup ?? 0) } ?? starts.first
        let groups = browser.groups.filter { $0.block == current?.block }
        return ScrollViewReader { proxy in
            VStack(spacing: 4) {
                if starts.count > 1, let block = current?.block {
                    Menu(block.title) {
                        ForEach(starts) { start in
                            if let range = start.block {
                                Button(range.title) { jump(to: start, proxy: proxy) }
                            }
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Number range, \(block.title)")
                }
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(browser.groups) { group in
                                Section {
                                    ForEach(group.rows) { row in
                                        entryButton(row)
                                            .id(RowTarget(group: group.id, place: row.id))
                                    }
                                } header: {
                                    VStack(alignment: .leading, spacing: 0) {
                                        if group.startsBlock, let block = group.block {
                                            Text(block.title).font(.headline.bold()).monospacedDigit()
                                                .padding(.horizontal, 8).padding(.top, 12)
                                                .accessibilityAddTraits(.isHeader)
                                        }
                                        if isLexicon {
                                            Text(group.letter).font(.system(size: 17, design: .serif))
                                                .foregroundStyle(Color.lampOriginalLanguage).padding(8)
                                                .accessibilityAddTraits(.isHeader)
                                        } else {
                                            LibrarySidebar.sidebarHeading(group.letter).padding(8)
                                                .accessibilityAddTraits(.isHeader)
                                        }
                                    }
                                    .id(group.id)
                                }
                            }
                        }
                        .scrollTargetLayout(isEnabled: starts.count > 1)
                    }
                    .onScrollTargetVisibilityChange(idType: RowTarget.self, threshold: 0.01) { visible in
                        let first = visible.lazy.map(\.group).min()
                        if topGroup != first { topGroup = first }
                    }
                    .onChange(of: scrollTarget, initial: true) { _, target in
                        if let target { proxy.scrollTo(target, anchor: .center) }
                        scrollTarget = nil
                    }
                    if groups.count > 1 { letterIndex(groups, proxy: proxy) }
                }
            }
        }
    }

    private func jump(to group: DictionaryListing.Group, proxy: ScrollViewProxy) {
        if let first = group.rows.first { choose(first) }
        proxy.scrollTo(group.id, anchor: .top)
    }

    private func letterIndex(_ groups: [DictionaryListing.Group], proxy: ScrollViewProxy) -> some View {
        return GeometryReader { geometry in
            let items = DictionaryIndexItem.fitted(groups.map(\.letter), height: geometry.size.height)
            VStack(spacing: 0) {
                ForEach(items) { item in
                    let group = groups[item.id]
                    Button { jump(to: group, proxy: proxy) } label: {
                        Text(item.label)
                            .frame(width: 20, height: DictionaryIndexItem.rowHeight)
                    }
                    .buttonStyle(.lampText(UnifiedSearchView.isOriginalLanguage(group.letter)
                        ? .lampOriginalLanguage : .lampLink))
                    .accessibilityLabel("Jump to \(item.range)")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxHeight: .infinity)
        }
        .frame(width: 20)
    }
}

struct DictionaryEntryDetail: View {
    let row: DictionaryListing.Row
    let linkedPage: DictionaryArticlePage?
    let catalog: DictionaryCatalog?
    let choose: (DictionaryListing.Row) -> Void
    let pinBesideReader: (LampPinnedItem) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let place = linkedPage?.place ?? row.selected.place
                    let dictionary = catalog?.bibleDictionaryIDs.contains(place.moduleID) == true
                    if row.words.count > 1 {
                        DictionaryEntryHeader(row: row, sources: catalog?.shelf.dictionaries ?? [],
                                              lexiconKey: dictionary ? nil : place.key.string, choose: choose)
                    }
                    DictionaryBody(
                        place: place, initial: linkedPage, lexicon: !dictionary,
                        showsTitle: row.words.count == 1, pin: dictionary ? pinBesideReader : nil
                    )
                    .id(place)
                }
                .frame(maxWidth: 670, alignment: .leading)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            .task(id: linkedPage?.place) {
                guard let page = linkedPage else { return }
                proxy.scrollTo(page.landing.blockIndex, anchor: .top)
                if let child = page.landing.child { proxy.scrollTo(child, anchor: .top) }
            }
            #if DEBUG || LAMP_MEASURE
            .onAppear { LampMeasure.dictionaryArticleAppeared() }
            #endif
        }
    }
}

struct DictionaryEntryHeader: View {
    let row: DictionaryListing.Row
    let sources: [LampDictionarySource]
    let lexiconKey: String?
    let choose: (DictionaryListing.Row) -> Void

    var chips: DictionaryEntryChips {
        DictionaryEntryChips(row: row, sources: sources, choose: choose)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DictionaryTitle(title: row.selected.title, lexiconKey: lexiconKey)
                .textSelection(.enabled)
                .id(-1)
            chips
        }
    }
}

struct DictionaryEntryChips: View {
    @Environment(\.colorScheme) private var colorScheme

    let row: DictionaryListing.Row
    let sources: [LampDictionarySource]
    let choose: (DictionaryListing.Row) -> Void

    private func chipLabel(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .foregroundStyle(selected ? Color.primary : Color.lampSecondaryText)
            .background {
                if selected {
                    LampChosenSegment()
                        .overlay {
                            if colorScheme == .light {
                                Capsule().strokeBorder(Color.lampSecondaryText.opacity(0.55))
                            }
                        }
                } else {
                    Capsule().strokeBorder(Color.lampCardStroke, lineWidth: 0.5)
                }
            }
            .contentShape(Capsule())
    }

    func select(_ place: DictionaryArticlePlace) {
        guard !row.selected.place.sameEntry(as: place), let next = row.selecting(place) else { return }
        choose(next)
    }

    var body: some View {
        WrappingRow(constrainOversizedItems: true) {
            ForEach(LampDictionaryIndex.entryLabels(for: row.words, sources: sources), id: \.word.place) { chip in
                let selected = row.selected.place == chip.word.place
                Button {
                    select(chip.word.place)
                } label: {
                    ViewThatFits(in: .horizontal) {
                        chipLabel(chip.label, selected: selected)
                        chipLabel(chip.compactLabel, selected: selected)
                    }
                }
                .buttonStyle(.plain)
                .clipShape(Capsule())
                .accessibilityLabel(chip.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(chip.label)
            }
        }
    }
}

private struct DictionaryTitle: View {
    let title: String
    let lexiconKey: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let lexiconKey { Text(lexiconKey).foregroundStyle(Color.lampOriginalLanguage) }
            Text(title)
                .font(.system(size: 32, weight: .bold, design: .serif))
                .foregroundStyle(lexiconKey != nil || UnifiedSearchView.isOriginalLanguage(title)
                                 ? Color.lampOriginalLanguage : .primary)
        }
    }
}

private struct DictionaryBody: View {
    @Environment(StudyPaneState.self) private var pane
    let place: DictionaryArticlePlace
    var initial: DictionaryArticlePage?
    let lexicon: Bool
    var showsTitle = true
    var pin: ((LampPinnedItem) -> Void)?
    @EnvironmentObject private var model: LibraryModel
    @State private var page: DictionaryArticlePage?
    @State private var missing = false

    /// The entry as a pin holds it. A lexicon's has no pin button here, but
    /// can have been pinned from the study pane.
    private var shown: LampPinnedItem? {
        (initial ?? page).map { lexicon ? $0.entry.lexiconPin : $0.dictionaryPin }
    }

    var body: some View {
        Group {
            if let page = initial ?? page {
                VStack(alignment: .leading, spacing: 12) {
                    if showsTitle || pin != nil {
                        HStack(alignment: .firstTextBaseline) {
                            if showsTitle {
                                Text(page.entry.moduleName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let pin {
                                PinBesideReaderButton(item: page.dictionaryPin, pane: pane, alignment: .trailing, pin: pin)
                                    .buttonStyle(.lampSecondary)
                                    .controlSize(.small)
                            }
                        }
                    }
                    if showsTitle {
                        DictionaryTitle(title: page.title, lexiconKey: lexicon ? page.entry.key : nil)
                            .id(-1)
                    }
                    Divider()
                    DictionaryArticleView(page: page)
                        .environment(\.dictionaryLinkKind, lexicon ? .lexicon : .dictionary)
                }
                .textSelection(.enabled)
            } else if missing {
                Text("Entry not found.").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .modifier(OffersPin(item: pin == nil ? nil : shown, shown: shown?.id))
        .task(id: model.dictionaryBrowseKey(place.moduleID.string)) {
            guard initial == nil else { return }
            let read = try? await DictionaryArticlePage.read(place, library: model.library)
            guard !Task.isCancelled else { return }
            page = read
            missing = read == nil
        }
    }
}
