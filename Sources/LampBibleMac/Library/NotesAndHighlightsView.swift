import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

extension LampNotesAndHighlights.Item {
    @MainActor
    func open(
        in reader: ReaderWorkspace, pane: StudyPaneState, model: LibraryModel, select: (LibrarySection) -> Void
    ) {
        let translation = translationID.flatMap { LampTranslationID.held($0, among: model.installedTranslationIDs) }
        reader.openReference(reference, translationID: translation ?? reader.selectedTranslationID ?? model.selectedTranslationID)
        select(.reader)
        if kind == .note {
            pane.showVerseNotes(moduleID: isInstalled ? nil : moduleID, in: model)
        }
    }
}

@MainActor @Observable
final class NotesAndHighlightsList {
    typealias Query = LampNotesAndHighlights

    var query = Query() {
        didSet {
            guard query != oldValue else { return }
            if query.text != oldValue.text { pendingSearch = true }
            listedIDs.removeAll()
            reload()
        }
    }
    private(set) var request = 0
    private(set) var items: [Query.Item]?
    private(set) var next: Query.Cursor?
    private(set) var failure: String?
    @ObservationIgnored private var listedIDs = Set<Query.ID>()
    private var pendingSearch = false
    private var appending = false
    private let limit: Int
    private let debounce: @MainActor () async throws -> Void

    init(limit: Int = 50, debounce: @escaping @MainActor () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(250))
    }) {
        self.debounce = debounce
        self.limit = limit
    }

    func reload() {
        next = nil
        appending = false
        failure = nil
        request += 1
    }

    // The list owns the read so scrolling the progress row away doesn't cancel it.
    func reachedEnd(at cursor: Query.Cursor) {
        guard cursor == next, !appending else { return }
        appending = true
        request += 1
    }

    func load(from library: LampLibrary) async {
        await load { query, cursor, size in
            try await library.notesAndHighlights(query, after: cursor, limit: size)
        }
    }

    func load(read: (Query, Query.Cursor?, Int) async throws -> Query.Page) async {
        let ticket = request
        do {
            if pendingSearch {
                try await debounce()
                guard !Task.isCancelled, request == ticket else { return }
                pendingSearch = false
            }
            if appending, let next {
                let page = try await read(query, next, limit)
                guard !Task.isCancelled, request == ticket else { return }
                items?.append(contentsOf: page.items.filter { listedIDs.insert($0.id).inserted })
                self.next = page.next
                appending = false
                return
            }

            // Keep the existing rows in place until the whole visible range is fresh.
            var rows: [Query.Item] = []
            var cursor: Query.Cursor?
            let target = listedIDs.isEmpty ? limit : listedIDs.count
            var seen = Set<Query.ID>()
            repeat {
                let page = try await read(query, cursor, min(500, target - rows.count))
                guard !Task.isCancelled, request == ticket else { return }
                rows.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
                cursor = page.next
            } while rows.count < target && cursor != nil
            items = rows
            failure = nil
            listedIDs = seen
            next = cursor
        } catch {
            guard !Task.isCancelled, request == ticket else { return }
            next = nil
            appending = false
            failure = error.localizedDescription
        }
    }
}

struct NotesAndHighlightsView: View {
    let model: LibraryModel
    let open: (LampNotesAndHighlights.Item) -> Void
    @State private var list = NotesAndHighlightsList()

    var body: some View {
        NotesAndHighlightsContent(list: list, open: open)
            .placeTask(id: list.request) { await list.load(from: model.library) }
            .onReceive(model.notesAndHighlightsChanged) { list.reload() }
            .placeChrome {
                $0.navigationTitle(LampLibraryPlace.notesAndHighlights.displayName)
                    .navigationSubtitle("")
            }
    }
}

struct NotesAndHighlightsContent: View {
    @Bindable var list: NotesAndHighlightsList
    let open: (LampNotesAndHighlights.Item) -> Void
    private let place = LampLibraryPlace.notesAndHighlights

    var body: some View {
        VStack(spacing: 0) {
            filters.padding(.vertical, 18)
            Divider()
            if let items = list.items, !items.isEmpty || list.failure == nil {
                if items.isEmpty {
                    // The rest of the page, or the filters above are centred
                    // with it.
                    empty.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { item in
                                Button { open(item) } label: {
                                    NoteOrHighlightRow(item: item, search: list.query.text)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                            if let cursor = list.next {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .task(id: cursor) { list.reachedEnd(at: cursor) }
                            } else if let failure = list.failure {
                                HStack {
                                    Text(failure)
                                    Button("Try Again") { list.reload() }
                                }
                                .padding()
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            } else if let failure = list.failure {
                ContentUnavailableView {
                    Label("Couldn’t Load Notes & Highlights", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { list.reload() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }

    private var filters: some View {
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { kindPicker; Spacer(); orderPicker }
                VStack { kindPicker; orderPicker }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { search; colors }
                VStack(spacing: 10) { search; colors }
            }
        }
    }

    private var kindPicker: some View {
        LampSegmentedPicker("Show", selection: Binding(
            get: { list.query.kind },
            set: { kind in
                if kind == .note { list.query.color = nil }
                if kind == .highlight { list.query.text = "" }
                list.query.kind = kind
            }), items: [
                .init(id: nil, title: "All"), .init(id: .note, title: "Notes"),
                .init(id: .highlight, title: "Highlights")
            ])
    }

    private var orderPicker: some View {
        LampSegmentedPicker("Sort by", selection: $list.query.order, items: [
            .init(id: .canonical, title: "Bible Order"), .init(id: .dateChanged, title: "Date Changed")
        ])
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.lampSecondaryText)
            TextField("Search notes", text: $list.query.text)
                .textFieldStyle(.plain)
                .frame(minWidth: 110)
            if !list.query.text.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { list.query.text = "" }
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .disabled(list.query.kind == .highlight || list.query.color != nil)
    }

    private var colors: some View {
        HStack(spacing: 4) {
            Group {
                if list.query.color == nil {
                    Text("All Colors").foregroundStyle(Color.lampSecondaryText)
                } else {
                    Button("All Colors") { list.query.color = nil }
                        .buttonStyle(.lampText)
                }
            }
            .padding(.trailing, 4)
            ForEach(LampHighlightPalette.all, id: \.hex) { entry in
                let selected = list.query.color == entry.hex
                Button {
                    list.query.color = selected ? nil : entry.hex
                } label: {
                    HighlightSwatch(color: Color(lampHex: entry.hex) ?? .primary, isSelected: selected, size: 19)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(entry.name)
            }
        }
        .fixedSize()
        .disabled(list.query.kind == .note || !list.query.text.isEmpty)
    }

    @ViewBuilder private var empty: some View {
        if list.query.kind != nil || list.query.color != nil || !list.query.text.isEmpty {
            ContentUnavailableView {
                Label("No Matches", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Filters") { list.query = .init(order: list.query.order) }
            }
        } else {
            ContentUnavailableView(
                "No Notes or Highlights", systemImage: place.systemImage,
                description: Text("In Reader, choose a verse to add a note or select words to highlight them.")
            )
        }
    }
}

private struct NoteOrHighlightRow: View {
    let item: LampNotesAndHighlights.Item
    let search: String
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let hex = item.color {
                    let entry = LampHighlightPalette.all.first { $0.hex == hex }
                    HighlightSwatch(
                        color: Color(lampHex: hex) ?? Color(lampHex: LampHighlightPalette.fallback.hex)!,
                        isSelected: false, size: 16
                    )
                    .accessibilityLabel("\(entry?.name ?? hex) highlight")
                } else {
                    Image(systemName: "note.text")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.lampSecondaryText)
                        .accessibilityLabel("Note")
                }
            }
            .frame(width: 24, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(LampBibleReferenceFormatter.describeRange(from: item.reference, to: item.endReference))
                        .font(.system(size: LampMetrics.listTitleSize, weight: .semibold))
                        .foregroundStyle(Color.lampLink)
                        .layoutPriority(1)
                    Text(item.moduleName)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let date = item.lastModified {
                        Text(date, format: .dateTime.month(.abbreviated).day().year())
                    }
                }
                .font(.system(size: LampMetrics.listDetailSize))
                .foregroundStyle(Color.lampSecondaryText)
                excerpt.lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .contentShape(.rect)
        .background(hovered ? Color.lampRowHover : Color.clear, in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius))
        .onHover { hovered = $0 }
    }

    private var excerpt: Text {
        if item.kind == .highlight {
            return Text(item.excerpt.isEmpty ? "Verse text unavailable" : item.excerpt)
        }
        let prose = WritingStatistics.snippet(from: item.excerpt, limit: 300)
        guard !search.isEmpty else { return Text(prose) }
        return .lampMarked(LampSearchQuery(search).markedSnippet(prose))
    }
}
