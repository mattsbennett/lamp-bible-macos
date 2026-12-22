import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

extension LampPinnedItem {
    private var passageID: String {
        [moduleID, key].map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")
    }

    var bookPassage: String { "book." + passageID }
    var writingPassage: String { "writing." + passageID }

    var dictionaryPlace: DictionaryArticlePlace? {
        guard kind == .bibleDictionaryEntry || kind == .lexiconEntry else { return nil }
        return DictionaryArticlePlace(moduleID: moduleID, key: key)
    }
}

extension LampStudyPane {
    var pinPassage: String? {
        guard case .pinned(let item) = showing else { return nil }
        switch item.kind {
        case .bookSection: return item.bookPassage
        case .writing: return item.writingPassage
        default: return item.dictionaryPlace?.scrollPassage
        }
    }
}

extension LampDictionaryLink {
    // Inline entry keys resolve in the named module.
    func entryColor(in kind: LampDictionarySource.Kind) -> Color {
        kind == .lexicon || LampStrongsKey.typedKey(key) != nil ? .lampOriginalLanguage : .lampLink
    }
}

extension EnvironmentValues {
    @Entry var studyPinHost: CommandPaletteWindows.Host?
}

/// A standalone book or writing window sends the request to one library window.
struct RequestStudyPinButton: View {
    let item: LampPinnedItem?
    var inToolbar = false
    @Environment(\.studyPinHost) private var host
    @Environment(\.openWindow) private var openWindow
    static let request = Notification.Name("lamp.requestStudyPin")

    @State private var standaloneTarget: CommandPaletteWindows.Host?

    var body: some View {
        PinBesideReaderButton(item: item, pane: (host ?? standaloneTarget)?.pane, inToolbar: inToolbar) { item in
            if let window = host?.window ?? CommandPaletteWindows.frontmostLibrary() {
                if window.isMiniaturized { window.deminiaturize(nil) }
                if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
                NotificationCenter.default.post(name: Self.request, object: window, userInfo: ["item": item])
            } else {
                CommandPaletteWindows.pinForNextWindow = item
                openWindow(id: "reader")
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .onAppear { updateTarget() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            updateTarget()
        }
    }

    private func updateTarget() {
        if host == nil { standaloneTarget = CommandPaletteWindows.frontmostHost() }
    }
}

struct PinBesideReaderButton: View {
    let item: LampPinnedItem?
    let pane: StudyPaneState?
    var inToolbar = false
    var alignment: HorizontalAlignment = .leading
    let pin: (LampPinnedItem) -> Void

    var replacementLine: String? { item.flatMap { pane?.replacementLine(for: $0) } }

    var buttonHelp: String {
        if inToolbar, let replacementLine { return "Pin Beside Reader\n\(replacementLine)" }
        return "Pin Beside Reader"
    }

    func requestPin() {
        if let item { pin(item) }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Button("Pin Beside Reader", systemImage: "pin", action: requestPin)
                .disabled(item == nil)
                .help(buttonHelp)
            if !inToolbar, let replacementLine {
                Text(replacementLine).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(replacementLine)
            }
        }
    }
}

struct UnavailablePin: View {
    let item: LampPinnedItem
    @Environment(StudyPaneState.self) private var pane

    var body: some View {
        ContentUnavailableView {
            if item.kind == .bookSection {
                Label("Book Section Unavailable", systemImage: LampLibraryPlace.books.systemImage)
            } else {
                Label("Writing Unavailable", systemImage: LampLibraryPlace.writing.systemImage)
            }
        } description: {
            Text("“\(item.title)” couldn’t be found in your library.")
        } actions: {
            Button("Unpin") { pane.apply(.unpin) }
        }
        .studyPaneState()
    }
}

struct StudyPinControl: View {
    let choose: () -> Void
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.readerReferenceActions) private var references
    @State private var recent: [LampPinnedItem] = []

    private var selected: Bool {
        if case .pinned = pane.study.showing { return true }
        return false
    }

    var body: some View {
        Group {
            if let item = pane.study.pinned {
                HStack(spacing: 2) {
                    Button { pane.apply(.showPinned) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pin").font(.caption)
                                .foregroundStyle(selected ? Color.accentColor : .lampSecondaryText)
                            Text(item.title).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : .lampSecondaryText)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel(item.title)
                    .help(item.title)
                    Menu { choices } label: {
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .frame(width: 16)
                    .accessibilityLabel("Pinned item menu, \(item.title)")
                }
                .frame(width: 126)
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(Color.accentColor).frame(height: 3) }
                }
            } else {
                Menu { choices } label: {
                    Label("Pin", systemImage: "pin")
                }
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onAppear { recent = pane.recentPins.entries }
        .onReceive(NotificationCenter.default.publisher(for: LampRecentPins.didChange)) { _ in
            recent = pane.recentPins.entries
        }
    }

    static func otherPins(_ recent: [LampPinnedItem], current: LampPinnedItem?) -> [LampPinnedItem] {
        recent.filter { $0.kind != .unknown && $0.id != current?.id }
    }

    static func source(_ item: LampPinnedItem, modules: [LampInstalledModule]) -> String {
        switch item.kind {
        case .bookSection:
            modules.first { $0.kind == .book && LampExactID($0.id) == item.id.moduleID }?.name ?? item.moduleID
        case .writing: LampLibraryPlace.writing.displayName
        case .bibleDictionaryEntry, .lexiconEntry, .unknown:
            modules.first { $0.kind == .dictionary && LampExactID($0.id) == item.id.moduleID }?.name ?? item.moduleID
        }
    }

    @ViewBuilder private var choices: some View {
        if let item = pane.study.pinned {
            Text(item.title).bold()
            Text(Self.source(item, modules: model.modules))
            Text("Pinned · Doesn’t follow the passage")
            Divider()
        }
        Section("Recent") {
            let other = Self.otherPins(recent, current: pane.study.pinned)
            if other.isEmpty { Text("No other pins") }
            ForEach(other) { item in
                Button("\(item.title) — \(Self.source(item, modules: model.modules))") {
                    pane.apply(.chooseRecent(item.id, from: pane.recentPins.entries))
                }
            }
        }
        Button("Choose…", action: choose)
        if let item = pane.study.pinned {
            Divider()
            if let place = item.dictionaryPlace {
                Button("Open in Dictionaries") { references.openPlace(place.link) }
            }
            if let link = item.writingLink(in: model.devotionals) {
                Button("Open in Writing") { references.openPlace(link) }
            }
            Button("Unpin") { pane.apply(.unpin) }
        }
    }
}

struct PinnedDictionaryEntries {
    private(set) var row: DictionaryListing.Row
    let sources: [LampDictionarySource]

    init?(pin: LampPinnedItem, moduleName: String, index: LampDictionaryIndex, sources: [LampDictionarySource]) {
        guard pin.kind == .bibleDictionaryEntry, let place = pin.dictionaryPlace,
              let entry = index.entry(named: pin.title) else { return nil }
        let listed = DictionaryListing.Row(title: entry.title, words: entry.headwords)
        if let selected = listed.selecting(place) {
            guard listed.words.count > 1 else { return nil }
            row = selected
            self.sources = sources
        } else {
            // A link can pin an unlisted entry. Keep it beside its visible alternatives.
            let current = LampDictionaryIndex.Headword(moduleID: pin.moduleID, key: pin.key, title: pin.title)
            row = DictionaryListing.Row(title: entry.title, words: [current] + listed.words)
            self.sources = sources + [.init(moduleID: pin.moduleID, name: moduleName, isHeadword: true)]
        }
    }

    func selecting(_ place: DictionaryArticlePlace) -> Self? {
        guard let selected = row.selecting(place) else { return nil }
        var copy = self
        copy.row = selected
        return copy
    }

    func chips(choose: @escaping (DictionaryListing.Row) -> Void) -> DictionaryEntryChips {
        DictionaryEntryChips(row: row, sources: sources, choose: choose)
    }

    /// Go's step pair while the chips show: a tab out of sight, and one with
    /// Chat over its tools, keep theirs mounted.
    @MainActor func steps(in pane: StudyPaneState) -> CommandPaletteWindows.Host.Steps? {
        pane.isSelectedTab && pane.column == .study ? .init(.entry, row.ends) : nil
    }
}

struct StudyPinnedItemView: View {
    let item: LampPinnedItem
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.readerReferenceActions) private var references
    @State private var book: PinnedBookPage?
    @State private var missingBook: PinnedBookPage.Request?
    @State private var landing: BookAnchorLanding?
    private var bookRequest: PinnedBookPage.Request? {
        guard item.kind == .bookSection else { return nil }
        return .init(moduleID: item.moduleID, sectionID: item.key, model: model)
    }

    @StateObject private var dictionary = DictionaryContent()
    struct Request: Equatable {
        let id: LampPinnedItem.ID
        let inventory: DictionaryBrowser.Inventory
    }
    private var request: Request? {
        guard item.dictionaryPlace != nil else { return nil }
        return Request(id: item.id, inventory: model.dictionaryInventory)
    }
    enum Load: Equatable {
        case unavailable(Request)
        case loaded(Request)

        static func missing(_ request: Request, catalog: DictionaryCatalog?) -> Self {
            catalog == nil ? .unavailable(request) : .loaded(request)
        }
    }
    @MainActor final class DictionaryContent: ObservableObject {
        @Published private(set) var page: DictionaryArticlePage?
        @Published private(set) var entries: PinnedDictionaryEntries?
        // A new page can keep the previous chips while its index loads.
        private var entriesInventory: DictionaryBrowser.Inventory?
        @Published private(set) var load: Load?
        @Published var visit = 0

        func show(_ destination: DictionaryArticlePage, inventory: DictionaryBrowser.Inventory, followingLink: Bool) {
            entries = entries?.selecting(destination.place)
            page = destination
            load = .loaded(Request(id: destination.dictionaryPin.id, inventory: inventory))
            visit = followingLink ? visit + 1 : 0
        }

        func chips(_ entries: PinnedDictionaryEntries, pane: StudyPaneState, model: LibraryModel) -> DictionaryEntryChips {
            entries.chips { next in
                guard pane.isStudyOnScreen, pane.column == .study,
                      case .pinned(let item) = pane.study.showing,
                      item.dictionaryPlace?.sameEntry(as: entries.row.selected.place) == true else { return }
                let lookup = pane.beginLink()
                let inventory = model.dictionaryInventory
                pane.articleTask = Task {
                    let destination = try? await DictionaryArticlePage.read(next.selected.place, library: model.library)
                    guard !Task.isCancelled, pane.isLinkWanted(lookup) else { return }
                    pane.articleTask = nil
                    guard let destination, inventory == model.dictionaryInventory,
                          pane.column == .study, pane.study.showing == .pinned(item) else { return }
                    self.show(destination, inventory: inventory, followingLink: false)
                    pane.apply(.pin(destination.dictionaryPin))
                }
            }
        }

        func loadArticle(_ item: LampPinnedItem, request: Request?, model: LibraryModel) async {
            guard !Task.isCancelled else { return }
            guard let request, let place = item.dictionaryPlace else {
                page = nil
                load = nil
                entries = nil
                visit = 0
                return
            }
            if load == .loaded(request), page != nil, entries != nil,
               entriesInventory == request.inventory { return }
            entries = entries?.selecting(place)
            let catalog = try? await model.dictionaryCatalog(for: request.inventory)
            guard !Task.isCancelled else { return }
            guard let catalog,
                  catalog.bibleDictionaryIDs.contains(place.moduleID) == (item.kind == .bibleDictionaryEntry) else {
                entries = nil
                page = nil
                load = .missing(request, catalog: catalog)
                return
            }
            if load != .loaded(request) {
                let read = try? await DictionaryArticlePage.read(place, library: model.library, current: page)
                guard !Task.isCancelled else { return }
                page = read
                load = .loaded(request)
                visit = 0
            }
            guard item.kind == .bibleDictionaryEntry, let page,
                  case .dictionaries(let index) = try? await catalog.load(.allDictionaries),
                  !Task.isCancelled else { return }
            entriesInventory = request.inventory
            entries = PinnedDictionaryEntries(pin: page.dictionaryPin, moduleName: page.entry.moduleName,
                                              index: index, sources: catalog.shelf.dictionaries)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let previous = pane.study.backSteps.first {
                    Button("Back to \(previous.title)", systemImage: "chevron.left") { pane.apply(.back) }
                        .buttonStyle(.lampText)
                        .lineLimit(1)
                        .help("Back to \(previous.title)")
                }
                Spacer(minLength: 0)
                Text("Doesn’t follow the passage").font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, StudyPaneMetrics.contentInset)
            .padding(.vertical, 9)
            Divider()
            if item.kind == .writing {
                PinnedWritingView(item: item).id(item.id)
            } else if item.kind == .bookSection {
                if let book, book.request == bookRequest {
                    PinnedBookSectionView(page: book, landing: $landing)
                        .environment(\.bookLinkActions, actions)
                        .id(item.id)
                } else if bookRequest == nil || bookRequest == missingBook {
                    UnavailablePin(item: item)
                } else {
                    ProgressView().studyPaneState()
                }
            } else if let page = dictionary.page, item.dictionaryPlace?.sameEntry(as: page.place) == true {
                article(page).id(item.id)
            } else if let request, dictionary.load == .unavailable(request) {
                ContentUnavailableView("Dictionaries Unavailable", systemImage: "character.book.closed")
                    .studyPaneState()
            } else if let request, dictionary.load == .loaded(request) {
                ContentUnavailableView("Entry Not Found", systemImage: "character.book.closed")
                    .studyPaneState()
            } else {
                ProgressView().studyPaneState()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: bookRequest) { [bookRequest] in
            guard !Task.isCancelled else { return }
            // A link resolved the destination before changing the pin.
            if let book, book.request == bookRequest { return }
            book = nil
            landing = nil
            missingBook = nil
            guard let bookRequest else { return }
            let read = try? await PinnedBookPage.read(bookRequest, library: model.library)
            guard !Task.isCancelled else { return }
            if let read { book = read } else { missingBook = bookRequest }
        }
        .task(id: request) { [request] in
            await dictionary.loadArticle(item, request: request, model: model)
        }
    }

    private func article(_ page: DictionaryArticlePage) -> some View {
        let entries = dictionary.entries?.selecting(page.place)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        if entries == nil {
                            Text(page.entry.moduleName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        Text(page.title).font(.system(size: 26, weight: .bold, design: .serif))
                    }
                    .id(-1)
                    if let entries {
                        let chips = dictionary.chips(entries, pane: pane, model: model)
                        chips.modifier(TakesSteps(steps: entries.steps(in: pane)) { forward in
                            if let next = chips.row.stepped(forward: forward) { chips.choose(next) }
                        })
                    }
                    DictionaryArticleView(page: page)
                }
                .padding(StudyPaneMetrics.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.bookLinkActions, actions)
                .environment(\.insidePinnedArticle, true)
                .environment(\.dictionaryLinkKind, item.kind == .lexiconEntry ? .lexicon : .dictionary)
                .background(ScrollMemoryLink(memory: pane.scrollMemory, passage: page.place.scrollPassage))
            }
            .task(id: dictionary.visit) {
                guard dictionary.visit > 0, !Task.isCancelled else { return }
                proxy.scrollTo(page.landing.blockIndex, anchor: .top)
                if let child = page.landing.child { proxy.scrollTo(child, anchor: .top) }
                dictionary.visit = 0
            }
        }
    }

    private var actions: BookLinkActions {
        pane.pinnedLinks(model: model, references: references, showBook: { page, target in
            book = page
            landing = target
        }, showEntry: { entry in
            let destination = entry.page
            pane.scrollMemory.cancelRestore()
            dictionary.show(destination, inventory: model.dictionaryInventory, followingLink: true)
        })
    }
}

extension StudyPaneState {
    func pinnedLinks(
        model: LibraryModel, references: ReaderReferenceActions,
        showBook: @escaping @MainActor (PinnedBookPage, BookAnchorLanding) -> Void,
        showEntry: @escaping @MainActor (StudyPeek) -> Void
    ) -> BookLinkActions {
        BookLinkActions(opensDictionaryURLs: true, bookURLFallback: references.openPlace, open: { [self] link, otherwise in
            if case .book(let module?, let section?, let anchor) = link {
                followBookSection(moduleID: module, sectionID: section, anchor: anchor, model: model,
                                  show: showBook, otherwise: otherwise)
            } else if let place = DictionaryArticlePlace(link: link) {
                openStudyEntry(place, model: model, command: BookLinkActions.commandClick,
                               show: showEntry, otherwise: otherwise)
            } else {
                openArticleReference(link, model: model, openPlace: references.openPlace, otherwise: otherwise)
            }
        }, followed: { self.supersedeLinks() }, previewPassage: { references.openInCurrent($0.startReference) })
    }
}

extension EnvironmentValues {
    @Entry var dictionaryLinkKind: LampDictionarySource.Kind = .lexicon
    @Entry var insidePinnedArticle = false
}
