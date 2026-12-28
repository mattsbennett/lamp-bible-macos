import AppKit
import LampCore
import LampPresentationUI
import SwiftUI

/// The library's decks, as Books shows its shelf: each by its first slide,
/// its title, how long it is and when it was last changed, and the writing
/// it was built from. A deck opens in Slide Studio's own window, where it is
/// edited beside what it is built from and presented full screen.
///
/// Before this, a deck was reached from its writing's More menu, by name in
/// the palette, or from the menu in Slide Studio's sidebar heading; a deck
/// with no writing had no list at all.
struct PresentationsLibraryView: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.isPlaceShown) private var isPlaceShown
    @ObservedObject var inbox = SlideStudioInbox.shared
    @State private var query = ""
    @State private var filter: LampPresentationShelf.Filter = .all
    @AppStorage("presentations.sortOrder") private var sortRawValue = LampPresentationShelf.Sort.recent.rawValue
    @AppStorage("presentations.layout") private var layoutRawValue = Layout.grid.rawValue
    @Environment(\.colorScheme) private var colorScheme
    /// Shows a deck's writing in Writing.
    let openWriting: (String) -> Void

    /// Covers to recognise a deck by, or rows to scan many.
    enum Layout: String, CaseIterable, Identifiable {
        case grid = "Grid"
        case list = "List"
        var id: Self { self }
        var systemImage: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
    }

    private var sort: LampPresentationShelf.Sort { LampPresentationShelf.Sort(rawValue: sortRawValue) ?? .recent }
    private var layout: Layout { Layout(rawValue: layoutRawValue) ?? .grid }

    private var store: LampPresentationDeckStore {
        LampPresentationDeckStore(rootURL: model.library.rootURL)
    }

    /// The decks as last read; nil until they have been.
    private var entries: [SlideStudioInbox.DatedDeck]? {
        inbox.kept.flatMap { $0.rootURL == model.library.rootURL ? $0.decks : nil }
    }

    private var readError: String? {
        inbox.kept.flatMap { $0.rootURL == model.library.rootURL ? $0.error : nil }
    }

    /// The writings the decks were built from, by title.
    private var writingTitles: [String: String] {
        let named = Set((entries ?? []).compactMap(\.deck.writingID))
        return Dictionary(
            model.devotionals.lazy.filter { named.contains($0.id) }.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func shelf(of entries: [SlideStudioInbox.DatedDeck], titles: [String: String]) -> LampPresentationShelf {
        LampPresentationShelf(decks: entries.map { entry in
            LampPresentationShelf.Deck(entry.deck, modified: entry.modified) { titles[$0] }
        })
    }

    private struct Shown: Identifiable {
        let entry: SlideStudioInbox.DatedDeck
        let writing: String?
        var id: String { entry.id }
    }

    private func shown(_ entries: [SlideStudioInbox.DatedDeck], on shelf: LampPresentationShelf) -> [Shown] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shelf.shown(filter: filter, sort: sort, query: query).compactMap { deck in
            byID[deck.id].map { Shown(entry: $0, writing: deck.writingTitle) }
        }
    }

    @ViewBuilder private func decks(titles: [String: String]) -> some View {
        // Each once for the whole body.
        let entries = entries
        let shelf = shelf(of: entries ?? [], titles: titles)
        let shown = shown(entries ?? [], on: shelf)
        Group {
            if entries?.isEmpty != false, let readError {
                ContentUnavailableView(
                    "Unable to Open Decks",
                    systemImage: "exclamationmark.triangle",
                    description: Text(readError)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries == nil {
                Color.clear
            } else if entries?.isEmpty == true {
                LampEmptyState(
                    systemImage: LampLibraryPlace.decks.systemImage,
                    caption: LampLibraryPlace.decks.displayName,
                    title: "No Decks Yet",
                    message: "Decks you build from your writing, or begin here, are kept here, ready to edit or present."
                ) {
                    Button("New Deck", systemImage: "plus", action: newDeck)
                        .buttonStyle(.lampProminent)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        filterChips(shelf)
                        if shown.isEmpty {
                            ContentUnavailableView.search(text: query)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 40)
                        }
                        switch layout {
                        case .grid:
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 24, alignment: .top)],
                                alignment: .leading,
                                spacing: 28
                            ) {
                                ForEach(shown) { deck in
                                    card(deck.entry, writing: deck.writing)
                                }
                            }
                        case .list:
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(shown) { deck in
                                    row(deck.entry, writing: deck.writing)
                                    Divider()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                }
            }
        }
    }

    var body: some View {
        // Out of view, a deck saved in Slide Studio draws no cover here. Read
        // in there, the writings would draw it all again at each autosave.
        let titles = writingTitles
        OutOfSightUpdates(isShown: isPlaceShown) { decks(titles: titles) }
            .equatable()
            .placeChrome {
                $0.navigationTitle(LampLibraryPlace.decks.displayName)
                    .searchable(text: $query, placement: .toolbar, prompt: "Find a deck")
                    .toolbar {
                        ToolbarItemGroup {
                            // `LampSegmentedPicker`, not the system's: Grid or List is a
                            // choice among modes, which ColorRules.md keeps clear of the
                            // accent, and the shelf was one of the last two panes still
                            // on the accent-filled system control.
                            LampSegmentedPicker(
                                "View",
                                selection: $layoutRawValue,
                                items: Layout.allCases.map {
                                    .init(id: $0.rawValue, title: $0.rawValue, systemImage: $0.systemImage)
                                }
                            )
                            .controlSize(.small)
                            .help("Show decks as covers or as a list")
                            Menu {
                                Picker("Sort By", selection: $sortRawValue) {
                                    ForEach(LampPresentationShelf.Sort.allCases) { sort in
                                        Text(sort.rawValue).tag(sort.rawValue)
                                    }
                                }
                                .pickerStyle(.inline)
                            } label: {
                                Label("Sort", systemImage: "arrow.up.arrow.down")
                            }
                            .fittingToolbarLabel()
                            .help("Sort decks")
                            Button(action: newDeck) {
                                Label("New Deck", systemImage: "plus")
                            }
                            .fittingToolbarLabel()
                            .help("Start a new deck")
                        }
                    }
            }
            .toolbarLabelsFit(from: 560)
            // One read for each visit, behind the decks as last read. The inbox
            // reads again when a deck is made, saved, renamed or removed.
            .onPlaceShown { inbox.refreshDecks(rootURL: model.library.rootURL, force: true) }
    }

    private func filterChips(_ shelf: LampPresentationShelf) -> some View {
        HStack(spacing: 8) {
            ForEach(LampPresentationShelf.Filter.allCases) { choice in
                // For the search as it stands: the count agrees with the
                // decks beneath it.
                let count = shelf.count(of: choice, query: query)
                Button {
                    filter = choice
                } label: {
                    HStack(spacing: 5) {
                        Text(choice.rawValue)
                        Text("\(count)").foregroundStyle(Color.lampSecondaryText).monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .lampFilterChip(isChosen: filter == choice, compact: true)
            }
        }
    }

    private func card(_ entry: SlideStudioInbox.DatedDeck, writing: String?) -> some View {
        let deck = entry.deck
        let first = deck.slides.first { !$0.isHidden } ?? deck.slides.first
        let count = deck.slides.filter { !$0.isHidden }.count
        return Button {
            open(deck)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let first {
                        SlideThumbnail(slide: first, style: LampPresentationSlideStyle(deck: deck), store: store)
                            .equatable()
                    } else {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.lampTileFill)
                            .aspectRatio(16 / 9, contentMode: .fit)
                    }
                }
                // At their own brightness in dark too: dimmed, the covers read
                // as washed out and harder still to tell apart.
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.lampCardStroke))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.12), radius: 6, y: 3)
                Text(deck.title.isEmpty ? "Untitled Deck" : deck.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(count) \(count == 1 ? "slide" : "slides") · \(entry.modified.formatted(.relative(presentation: .named)))")
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
                if let writing {
                    Label(writing, systemImage: LampLibraryPlace.writing.systemImage)
                        .font(.callout)
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(deck.title) in Slide Studio")
        .contextMenu {
            Button("Open in Slide Studio", systemImage: LampLibraryPlace.decks.systemImage) { open(deck) }
            if writing != nil, let id = deck.writingID {
                Button("Show Writing", systemImage: LampLibraryPlace.writing.systemImage) { openWriting(id) }
            }
        }
    }

    /// A deck as a row: a small cover, then its title, length, date and
    /// writing, for scanning many.
    private func row(_ entry: SlideStudioInbox.DatedDeck, writing: String?) -> some View {
        let deck = entry.deck
        let first = deck.slides.first { !$0.isHidden } ?? deck.slides.first
        let count = deck.slides.filter { !$0.isHidden }.count
        return Button {
            open(deck)
        } label: {
            HStack(alignment: .center, spacing: 14) {
                Group {
                    if let first {
                        SlideThumbnail(slide: first, style: LampPresentationSlideStyle(deck: deck), store: store)
                            .equatable()
                    } else {
                        RoundedRectangle(cornerRadius: 5).fill(Color.lampTileFill).aspectRatio(16 / 9, contentMode: .fit)
                    }
                }
                .frame(width: 112)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.lampCardStroke))
                VStack(alignment: .leading, spacing: 3) {
                    Text(deck.title.isEmpty ? "Untitled Deck" : deck.title)
                        .font(.headline)
                        .lineLimit(1)
                    // The writing beside its length and date, under the title,
                    // where the eye already is; at the row's far end it was
                    // a long way from the deck it belongs to.
                    HStack(spacing: 10) {
                        Text("\(count) \(count == 1 ? "slide" : "slides") · \(entry.modified.formatted(.relative(presentation: .named)))")
                        if let writing {
                            Label(writing, systemImage: LampLibraryPlace.writing.systemImage)
                                .lineLimit(1)
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
                }
                Spacer(minLength: 12)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(deck.title) in Slide Studio")
        .contextMenu {
            Button("Open in Slide Studio", systemImage: LampLibraryPlace.decks.systemImage) { open(deck) }
            if writing != nil, let id = deck.writingID {
                Button("Show Writing", systemImage: LampLibraryPlace.writing.systemImage) { openWriting(id) }
            }
        }
    }

    private func open(_ deck: LampPresentationDeck) {
        openWindow(id: "slide-studio", value: SlideStudioRequest(deckID: deck.id))
    }

    private func newDeck() {
        openWindow(id: "slide-studio", value: SlideStudioRequest(newDeckID: UUID().uuidString))
    }
}
