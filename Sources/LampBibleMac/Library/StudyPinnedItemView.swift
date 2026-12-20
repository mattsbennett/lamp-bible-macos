import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

extension LampPinnedItem {
    var dictionaryPlace: DictionaryArticlePlace? {
        guard kind == .bibleDictionaryEntry else { return nil }
        return DictionaryArticlePlace(moduleID: moduleID, key: key)
    }
}

extension LampStudyPane {
    var pinPassage: String? {
        guard case .pinned(let item) = showing else { return nil }
        return item.dictionaryPlace?.scrollPassage
    }
}

extension LampDictionaryLink {
    // Inline entry keys resolve in the named module.
    func entryColor(in kind: LampDictionarySource.Kind) -> Color {
        kind == .lexicon || LampStrongsKey.typedKey(key) != nil ? .lampOriginalLanguage : .lampLink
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

    private func source(_ item: LampPinnedItem) -> String {
        model.modules.first { $0.kind == .dictionary && LampExactID($0.id) == item.id.moduleID }?.name ?? item.moduleID
    }

    @ViewBuilder private var choices: some View {
        if let item = pane.study.pinned {
            Text(item.title).bold()
            Text(source(item))
            Text("Pinned · Doesn’t follow the passage")
            Divider()
        }
        Section("Recent") {
            let other = recent.filter { $0.kind == .bibleDictionaryEntry && $0.id != pane.study.pinned?.id }
            if other.isEmpty { Text("No other pins") }
            ForEach(other) { item in
                Button("\(item.title) — \(source(item))") {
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
            Button("Unpin") { pane.apply(.unpin) }
        }
    }
}

extension StudyPaneState {
    /// Resolve the entry before changing the pin. A missing link leaves Back
    /// intact, and a link to a lexicon opens in Dictionaries.
    func followPinnedArticle(
        _ place: DictionaryArticlePlace, model: LibraryModel,
        show: @escaping @MainActor (DictionaryArticlePage) -> Void,
        openPlace: @escaping @MainActor (LampApplicationLink) -> Void,
        otherwise: @escaping @MainActor () -> Void
    ) {
        let lookup = beginLink()
        let inventory = model.dictionaryInventory
        articleTask = Task { [weak self] in
            let catalog = try? await model.dictionaryCatalog(for: inventory)
            guard !Task.isCancelled else { return }
            let page = try? await DictionaryArticlePage.read(place, library: model.library)
            guard !Task.isCancelled, let self, isLinkWanted(lookup),
                  case .pinned = study.showing, !study.isChatOpen else { return }
            articleTask = nil
            guard inventory == model.dictionaryInventory, let catalog, let page else { otherwise(); return }
            guard catalog.bibleDictionaryIDs.contains(page.place.moduleID) else {
                openPlace(page.place.link)
                return
            }
            apply(.follow(page.dictionaryPin))
            show(page)
        }
    }
}

struct StudyPinnedItemView: View {
    let item: LampPinnedItem
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.readerReferenceActions) private var references
    @State private var page: DictionaryArticlePage?
    struct Request: Equatable {
        let id: LampPinnedItem.ID
        let inventory: DictionaryBrowser.Inventory
    }
    private var request: Request { Request(id: item.id, inventory: model.dictionaryInventory) }
    enum Load: Equatable {
        case unavailable(Request)
        case loaded(Request)

        static func missing(_ request: Request, catalog: DictionaryCatalog?) -> Self {
            catalog == nil ? .unavailable(request) : .loaded(request)
        }
    }
    @State private var load: Load?
    @State private var visit = 0
    @State private var others: [LampDictionaryIndex.Headword] = []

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
            if let page, page.dictionaryPin.id == item.id {
                article(page).id(item.id)
            } else if load == .unavailable(request) {
                ContentUnavailableView("Dictionaries Unavailable", systemImage: "character.book.closed")
                    .studyPaneState()
            } else if load == .loaded(request) {
                ContentUnavailableView("Entry Not Found", systemImage: "character.book.closed")
                    .studyPaneState()
            } else {
                ProgressView().studyPaneState()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: request) { [request] in
            guard !Task.isCancelled else { return }
            others = []
            let catalog = try? await model.dictionaryCatalog(for: request.inventory)
            guard !Task.isCancelled else { return }
            guard let place = item.dictionaryPlace, let catalog,
                  catalog.bibleDictionaryIDs.contains(place.moduleID) else {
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
            guard let page, catalog.shelf.dictionaries.contains(where: { $0.id != place.moduleID }),
                  case .dictionaries(let index) = try? await catalog.load(.allDictionaries),
                  !Task.isCancelled else { return }
            others = index.entry(named: page.title)?.headwords.filter { !$0.place.sameEntry(as: place) } ?? []
        }
    }

    private func article(_ page: DictionaryArticlePage) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(page.entry.moduleName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(page.title).font(.system(size: 26, weight: .bold, design: .serif))
                    }
                    .id(-1)
                    DictionaryArticleView(page: page)
                    ForEach(others, id: \.place) { word in
                        Divider()
                        OtherDictionary(word: word, name: model.modules.first {
                            $0.kind == .dictionary && LampExactID($0.id) == word.place.moduleID
                        }?.name ?? word.moduleID)
                    }
                }
                .padding(StudyPaneMetrics.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.bookLinkActions, actions)
                .environment(\.insidePinnedArticle, true)
                .environment(\.dictionaryLinkKind, .dictionary)
                .background(ScrollMemoryLink(memory: pane.scrollMemory, passage: page.place.scrollPassage))
            }
            .task(id: visit) {
                guard visit > 0, !Task.isCancelled else { return }
                proxy.scrollTo(page.landing.blockIndex, anchor: .top)
                if let child = page.landing.child { proxy.scrollTo(child, anchor: .top) }
                visit = 0
            }
        }
    }

    private var actions: BookLinkActions {
        BookLinkActions(open: { link, otherwise in
            if let place = DictionaryArticlePlace(link: link) {
                pane.followPinnedArticle(place, model: model, show: { destination in
                    pane.scrollMemory.cancelRestore()
                    load = .loaded(Request(id: destination.dictionaryPin.id, inventory: model.dictionaryInventory))
                    others = []
                    page = destination
                    visit += 1
                }, openPlace: references.openPlace, otherwise: otherwise)
            } else {
                pane.openArticleReference(link, model: model, openPlace: references.openPlace, otherwise: otherwise)
            }
        }, followed: { pane.supersedeLinks() }, previewPassage: { references.openInCurrent($0.startReference) })
    }
}

extension EnvironmentValues {
    @Entry var dictionaryLinkKind: LampDictionarySource.Kind = .lexicon
    @Entry var insidePinnedArticle = false
}
