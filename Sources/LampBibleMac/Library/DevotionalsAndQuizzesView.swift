import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI
import UniformTypeIdentifiers

private enum WritingSortOrder: String, CaseIterable, Identifiable {
    case titleAscending = "Title (A–Z)"
    case titleDescending = "Title (Z–A)"
    case dateNewest = "Date (Newest First)"
    case dateOldest = "Date (Oldest First)"
    case recentlyModified = "Recently Modified"
    case recentlyCreated = "Recently Created"

    var id: Self { self }
}

enum WritingGroupBy: String, CaseIterable, Identifiable {
    case none = "None"
    case category = "Category"
    case collection = "Collection"
    case series = "Series"

    var id: Self { self }
}

/// One slot per listed writing. A full read checks the inputs off main
/// before publishing the list. Drawing a row never compares its text.
@MainActor
final class WritingRowSummaries {
    struct Entry: Sendable {
        let snippet: String?
        let statistics: WritingStatistics
    }

    @MainActor @Observable
    final class Slot {
        var entry: Entry?
        @ObservationIgnored var started = false
    }

    struct Key: Hashable, Sendable {
        let module: LampExactID
        let id: LampExactID
        let editable: Bool

        init(_ writing: LampDevotional) {
            module = LampExactID(writing.moduleID)
            id = LampExactID(writing.id)
            editable = writing.isEditable
        }
    }

    #if DEBUG || LAMP_MEASURE
    // SwiftUI renders on later turns, outside the task that hosted it.
    var testRecording: WritingOpenTally.Recording?
    var recording: WritingOpenTally.Recording? { testRecording ?? WritingOpenTally.current }
    #endif

    private var slots: [Key: Slot] = [:]
    private(set) var batch: Task<Void, Never>?

    func slot(for writing: LampDevotional) -> Slot {
        let key = Key(writing)
        if let slot = slots[key] { return slot }
        let slot = Slot()
        slots[key] = slot
        return slot
    }

    nonisolated static func sameInputs(_ a: LampDevotional, _ b: LampDevotional) -> Bool {
        LampExactID.same(a.content, b.content) && LampExactID.same(a.contentJSON, b.contentJSON)
            && LampExactID.same(a.summary, b.summary)
    }

    nonisolated static func reusable(from old: [LampDevotional], in updated: [LampDevotional]) -> Set<Key> {
        guard !old.isEmpty else { return [] }
        let previous = Dictionary(old.map { (Key($0), $0) }, uniquingKeysWith: { first, _ in first })
        var keep = Set<Key>()
        for writing in updated {
            let key = Key(writing)
            if let held = previous[key], sameInputs(held, writing) { keep.insert(key) }
        }
        return keep
    }

    func reset(keeping keys: Set<Key> = []) {
        batch?.cancel()
        slots = slots.filter { keys.contains($0.key) }
        for slot in slots.values { slot.started = slot.entry != nil }
    }

    func splice(id: LampExactID, current: LampDevotional?, prepared: Entry?) {
        slots = slots.filter { !$0.key.editable || $0.key.id != id }
        if let current, let prepared {
            let slot = slot(for: current)
            slot.started = true
            slot.entry = prepared
        }
    }

    #if DEBUG
    var beforePublishing: (() -> Void)?
    var didPublish: (([String]) -> Void)?
    #endif

    func prepareMissing(_ writings: [LampDevotional]) {
        // An appearance during preparation joins the existing work. If a
        // splice needs a new batch, take along its still unfinished rows.
        guard writings.contains(where: { !slot(for: $0).started }) else { return }
        let previous = batch
        previous?.cancel()
        let pending = writings.compactMap { writing -> (LampDevotional, Slot)? in
            let slot = slot(for: writing)
            guard slot.entry == nil else { return nil }
            slot.started = true
            return (writing, slot)
        }
        batch = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            // Let the last chunk land in any slots we kept before measuring
            // those same writings again.
            await previous?.value
            guard !Task.isCancelled else { return }
            let missing = await MainActor.run { pending.filter { $0.1.entry == nil } }
            // List doesn't report a viewport at publication. Fill in
            // library order, without waiting for the last long writing.
            let chunkSize = 4
            for start in stride(from: 0, to: missing.count, by: chunkSize) {
                let chunk = missing[start...].prefix(chunkSize)
                var results: [(Key, Slot, Entry)] = []
                for (writing, slot) in chunk {
                    if Task.isCancelled { break }
                    results.append((Key(writing), slot, self.entry(made: writing)))
                }
                guard !results.isEmpty else { return }
                await MainActor.run { [results] in
                    #if DEBUG
                    self.beforePublishing?()
                    var published: [String] = []
                    #endif
                    for (key, slot, entry) in results {
                        guard self.slots[key] === slot else { continue }
                        slot.entry = entry
                        #if DEBUG
                        published.append(key.id.string)
                        #endif
                    }
                    #if DEBUG
                    if !published.isEmpty { self.didPublish?(published) }
                    #endif
                }
            }
        }
    }

    nonisolated func entry(made devotional: LampDevotional) -> Entry {
        #if DEBUG || LAMP_MEASURE
        let start = Thread.isMainThread ? ContinuousClock.now : nil
        defer {
            if let start {
                let elapsed = LampMeasure.milliseconds(.now - start)
                MainActor.assumeIsolated {
                    recording?.tally.rowSummaries += 1
                    recording?.tally.rowSummaryMilliseconds += elapsed
                }
            }
        }
        #endif
        let source = devotional.summary?.isEmpty == false ? devotional.summary! : devotional.content
        let snippet = WritingStatistics.snippet(from: source, limit: 120)
        return Entry(
            snippet: snippet.isEmpty ? nil : snippet,
            statistics: WritingStatistics.measuring(markdown: devotional.displayMarkdown)
        )
    }
}

extension WritingStatistics {
    func duration(mode: LampReadingMode, wordsPerMinute: Int) -> String? {
        wordCount > 0 ? readingTimeDescription(mode: mode, wordsPerMinute: wordsPerMinute) : nil
    }
}

struct WritingRowSnippet: View {
    let entry: WritingRowSummaries.Entry?

    var body: some View {
        if let snippet = entry == nil ? " " : entry?.snippet {
            Text(snippet)
                .font(.system(size: LampMetrics.listDetailSize))
                .foregroundStyle(Color.lampSecondaryText)
                .lineLimit(2)
                .lineSpacing(1)
                .accessibilityHidden(entry == nil)
        }
    }
}

// A rename or a new date keeps the same summary but changes the row.
struct WritingRowLabels: Hashable {
    let title, module: String
    let date, series: String?

    init(_ writing: LampDevotional) {
        title = writing.title
        module = writing.moduleName
        date = writing.date
        series = writing.seriesName
    }
}

/// List asks for a row both to size it and to fill a cell. Share the
/// immutable content for those two hosts only until the list commits.
/// The slot is the version of the writing. Its entry goes from nil to
/// filled once, and a changed writing gets a new slot.
@MainActor
private final class OpeningRows {
    struct Key: Hashable {
        let slot: ObjectIdentifier
        let labels: WritingRowLabels
        let filled: Bool
        let locale: Locale
        let mode: LampReadingMode
        let speed: Int
        let decks: Int
    }

    // Hold the slot while using its identity. A reload can replace all
    // slots before the list commits.
    private var rows: [Key: (slot: WritingRowSummaries.Slot, view: AnyView)]? = [:]

    func finish() { rows = nil }

    func content(for key: Key, slot: WritingRowSummaries.Slot, make: () -> AnyView) -> AnyView {
        if let row = rows?[key] { return row.view }
        let row = make()
        rows?[key] = (slot, row)
        return row
    }
}

/// A change of text replaces the slot. Reading its entry here also
/// draws this row when a cold summary arrives. Selection
/// and the menu stay outside, so their actions always see the current pane.
private struct WritingListRow: View, Equatable {
    let devotional: LampDevotional
    let summary: WritingRowSummaries.Slot
    let summaries: WritingRowSummaries
    let openingRows: OpeningRows
    let readingMode: LampReadingMode
    let wordsPerMinute: Int
    let deckCount: Int
    @Environment(\.locale) private var locale
    #if DEBUG
    var rowDrawn: ((String, WritingRowSummaries.Entry?) -> Void)?
    #endif

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary === rhs.summary && WritingRowLabels(lhs.devotional) == WritingRowLabels(rhs.devotional)
            && lhs.readingMode == rhs.readingMode
            && lhs.wordsPerMinute == rhs.wordsPerMinute && lhs.deckCount == rhs.deckCount
    }

    var body: some View {
        #if DEBUG || LAMP_MEASURE
        summaries.recording?.tally.rowHosts += 1
        #endif
        let entry = summary.entry
        #if DEBUG
        rowDrawn?(devotional.id, entry)
        #endif
        let key = OpeningRows.Key(
            slot: ObjectIdentifier(summary), labels: WritingRowLabels(devotional), filled: entry != nil, locale: locale,
            mode: readingMode, speed: wordsPerMinute, decks: deckCount
        )
        return openingRows.content(for: key, slot: summary) { AnyView(rowBody(entry)) }
    }

    private func rowBody(_ entry: WritingRowSummaries.Entry?) -> some View {
        #if DEBUG || LAMP_MEASURE
        summaries.recording?.tally.rowBodies += 1
        #endif
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(devotional.title)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .medium))
                    .lineLimit(2)
                    // Two lines when it needs them: beside the lock badge the
                    // row measured it as one and cut it off.
                    .fixedSize(horizontal: false, vertical: true)
                // Only installed entries are worth badging. Nearly everything
                // in this list is the reader's own writing, so a badge on
                // every editable row marked nothing at all.
                if !devotional.isEditable {
                    Image(systemName: "lock")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                        .help("Installed writing — read only")
                        .accessibilityLabel("Read only")
                }
            }
            WritingRowSnippet(entry: entry)
            HStack(spacing: 5) {
                Text(metadata(entry))
                    .lineLimit(1)
                // A status, said in the row's quietest line, as a book's
                // place is said under its author.
                if deckCount > 0 {
                    let description = deckCount == 1 ? "Has a deck" : "Has \(deckCount) decks"
                    Image(systemName: LinkedPresentationDeckLookup.systemImage)
                        .imageScale(.small)
                        .help(description)
                        .accessibilityLabel(description)
                }
            }
            .font(.system(size: LampMetrics.listCaptionSize))
            .foregroundStyle(Color.lampSecondaryText)
        }
        .padding(.vertical, 6)
    }

    private func metadata(_ entry: WritingRowSummaries.Entry?) -> String {
        let duration = entry?.statistics.duration(mode: readingMode, wordsPerMinute: wordsPerMinute)
        let date = devotional.date.flatMap { value -> String? in
            guard !value.isEmpty else { return nil }
            guard let day = LampCalendarDate.date(from: value) else { return value }
            return day.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        }
        return devotional.writingRowMetadata(date: date, duration: duration, pending: entry == nil)
    }
}

/// A body search's answer: which writings held the query, and what it was
/// asked of.
struct BodyMatches: Equatable {
    let query: String
    /// The list this was found in, so a stale answer can be told apart from a
    /// current one even when the query is unchanged.
    let revision: Int
    let rows: Set<WritingRowSummaries.Key>
}

/// What a body search is for. A change to either starts it again.
private struct BodySearchKey: Equatable {
    let query: String
    let revision: Int
}

private struct WritingListSection: Identifiable {
    let id: String
    let title: String?
    let devotionals: [LampDevotional]
}

/// Which group of the writing list a writing is in, and what the group is
/// called.
///
/// A kind or a series is one group whatever case each writing spells it in,
/// told apart by its folded key as the category chips filter, and titled in
/// the spelling the library uses most. Grouped by the spelling instead,
/// "Bible class" and "Bible Class" were two groups under one chip that
/// counted them together.
struct WritingListGrouping {
    struct Group: Hashable {
        let id: String
        let title: String
    }

    let by: WritingGroupBy
    private let kinds: [String: String]
    private let series: [String: String]

    /// `library` is every writing, not only those shown, so a group keeps its
    /// title while a search narrows the list.
    init(by: WritingGroupBy, library: [LampDevotional]) {
        self.by = by
        kinds = by == .category ? LampWritingCategory.spellingsHeld(library.map(\.category)) : [:]
        series = by == .series ? LampWritingSeries.spellingsHeld(library.map(\.seriesName)) : [:]
    }

    func group(of devotional: LampDevotional) -> Group {
        switch by {
        case .none:
            return Group(id: "all-writing", title: "Writing")
        case .category:
            guard let key = LampWritingCategory.foldedKey(devotional.category),
                  let title = LampWritingCategory.displayName(kinds[key] ?? devotional.category)
            else { return Group(id: "uncategorized", title: "Uncategorized") }
            return Group(id: "category:" + key, title: title)
        case .collection:
            let name = Self.collectionName(of: devotional)
            return Group(id: "collection:" + name, title: name)
        case .series:
            guard let key = LampWritingSeries.foldedKey(devotional.seriesName),
                  let title = series[key] ?? LampWritingSeries.name(devotional.seriesName)
            else { return Group(id: "no-series", title: "No Series") }
            return Group(id: "series:" + key, title: title)
        }
    }

    static func collectionName(of devotional: LampDevotional) -> String {
        devotional.moduleID == "personal-devotionals" ? "My Writing" : devotional.moduleName
    }
}

struct DevotionalPresentationRequest: Codable, Hashable {
    let devotionalID: String
}

enum LinkedPresentationDeckLookup {
    static let systemImage = "rectangle.stack.badge.play"

    static func groupedByDevotional(rootURL: URL) throws -> [String: [LampPresentationDeck]] {
        var result: [String: [LampPresentationDeck]] = [:]
        for deck in try LampPresentationDeckStore(rootURL: rootURL).decks() {
            guard let devotionalID = deck.writingID else { continue }
            result[devotionalID, default: []].append(deck)
        }
        return result
    }

    static func decks(rootURL: URL, devotionalID: String) throws -> [LampPresentationDeck] {
        try groupedByDevotional(rootURL: rootURL)[devotionalID] ?? []
    }
}

/// What is done with a writing the library has, from wherever it is shown:
/// Writing's strip and menus, a writing's own window, and the menu bar.
@MainActor
struct WritingOutput {
    let model: LibraryModel
    let openWindow: OpenWindowAction
    /// The window that shows it, asked for once the writing is stored.
    let window: () -> NSWindow?

    /// Only My Writing's are exported by themselves. Another module is
    /// exported whole, in Modules.
    static func canExport(module: String) -> Bool { module == LampPersonalModule.writing.id }

    /// Does what the Writing menu's row of that id says.
    func choose(_ row: String, for devotional: LampDevotional, decks: [LampPresentationDeck] = []) {
        switch row {
        case "writing.showEditor": OpenWritingEditors.bringForward(devotional.id)
        case "writing.present": present(devotional)
        case "writing.share": share(devotional)
        case "writing.export": export(devotional)
        // One built since then is opened by its own row.
        case "writing.deck": if decks.isEmpty { openDeck(nil, for: devotional) }
        default:
            if let deck = decks.first(where: { "writing.deck.\($0.id)" == row }) { openDeck(deck.id, for: devotional) }
        }
    }

    /// Opens a deck by its id, or with none builds one.
    func openDeck(_ deck: String?, for devotional: LampDevotional) {
        openWindow(
            id: "slide-studio",
            value: deck.map { SlideStudioRequest(deckID: $0) } ?? SlideStudioRequest(devotionalID: devotional.id)
        )
    }

    /// Offers the stored writing to the share services, from the top of its
    /// window, where the toolbar's menu is. An installed one is stored as it is.
    func share(_ devotional: LampDevotional) {
        Task {
            var shared = devotional
            if devotional.isEditable {
                guard let stored = await model.storedWriting(devotional.id, title: devotional.title, doing: "shared") else { return }
                shared = stored
            }
            guard let view = window()?.contentView else { return }
            let top = view.isFlipped ? view.bounds.minY : view.bounds.maxY - 1
            let picker = NSSharingServicePicker(items: [shared.content as NSString])
            // The title as the subject, where a service has one, as the
            // ShareLink gave it.
            let subject = WritingShareSubject(shared.title)
            picker.delegate = subject
            WritingShareSubject.current = subject
            picker.show(
                relativeTo: NSRect(x: view.bounds.maxX - 60, y: top, width: 1, height: 1),
                of: view,
                preferredEdge: .minY
            )
        }
    }

    /// The writer's own once what its editors have is stored, as Share's:
    /// the presenter shows the stored writing.
    func present(_ devotional: LampDevotional) {
        guard devotional.isEditable else {
            return openWindow(id: "devotional-presenter", value: DevotionalPresentationRequest(devotionalID: devotional.id))
        }
        Task {
            guard let stored = await model.storedWriting(devotional.id, title: devotional.title, doing: "presented")
            else { return }
            openWindow(id: "devotional-presenter", value: DevotionalPresentationRequest(devotionalID: stored.id))
        }
    }

    /// Exported as stored, once any editor that has the writing has saved
    /// what it has (`LibraryModel.storedWriting`).
    func export(_ devotional: LampDevotional) {
        Task {
            guard let stored = await model.storedWriting(devotional.id, title: devotional.title, doing: "exported"),
                  stored.moduleID == LampPersonalModule.writing.id,
                  let window = window() else { return }
            do {
                let offer = try await model.library.sharedWritingOffer(id: stored.id)
                if let caution = LampLibraryAddition.sharedWritingCaution(
                    stored.title, missing: offer.missing, mediaBytes: offer.mediaBytes
                ) {
                    let answer = await Self.exportAlert(stored.title, caution: caution).beginSheetModal(for: window)
                    guard answer == .alertFirstButtonReturn else { return }
                }
                let panel = NSSavePanel()
                panel.title = "Export Writing"
                panel.nameFieldStringValue = offer.suggestedFilename
                panel.allowedContentTypes = [UTType(exportedAs: "com.neus.lamp-bible.lamp", conformingTo: .data)]
                panel.canCreateDirectories = true
                // On the writing's own window: the key window, after the
                // wait, may be another.
                guard await panel.beginSheetModal(for: window) == .OK, let destinationURL = panel.url else { return }
                // Read again, whole, with its media: the file is then of the
                // copy the editors said was in and of what the alert said.
                // Its date alone is kept to the second.
                let now = try await model.library.devotional(moduleID: stored.moduleID, id: stored.id)
                guard now == stored, try await model.library.sharedWritingOffer(id: stored.id) == offer else {
                    model.errorMessage = "\u{201C}\(stored.title)\u{201D} changed as it was being exported, "
                        + "so it was not exported. Try again."
                    return
                }
                try await model.library.exportSharedWriting(id: stored.id, to: destinationURL)
            } catch LampWritingShareFile.ReadError.tooLarge {
                model.errorMessage = "\u{201C}\(stored.title)\u{201D} has more media than one file can hold, "
                    + "so it was not exported."
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    static func exportAlert(_ title: String, caution: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Export \u{201C}\(title.isEmpty ? "Untitled" : title)\u{201D}?"
        alert.informativeText = caution
        alert.addButton(withTitle: "Export Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}

/// Gives a shared writing's title to a service that takes a subject,
/// such as Mail. Held until the next share: a picker keeps its delegate
/// weakly.
private final class WritingShareSubject: NSObject, NSSharingServicePickerDelegate {
    @MainActor static var current: WritingShareSubject?
    let subject: String

    init(_ subject: String) {
        self.subject = subject
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService
    ) -> NSSharingServiceDelegate? {
        sharingService.subject = subject
        return nil
    }
}

/// The row Writing's list has chosen: its id, and whether the row shown
/// for it is the writer's own.
private struct ChosenRow: Equatable {
    let id: String?
    let isEditable: Bool?
}

extension LampDevotional {
    var editableWritingModuleName: String? {
        isEditable && moduleID != LampPersonalModule.writing.id ? moduleName : nil
    }

    func writingRowMetadata(
        date: String?, duration: String?, sidebar: Bool = false, pending: Bool = false
    ) -> String {
        var parts = [editableWritingModuleName].compactMap { $0 }
        if !sidebar {
            if let seriesName, !seriesName.isEmpty {
                parts.append(seriesName)
            } else if !isEditable {
                parts.append(moduleName)
            }
        }
        parts += [date, duration].compactMap { $0 }
        if parts.isEmpty { return pending ? " " : "Empty draft" }
        return parts.joined(separator: " · ")
    }

    func matchesWritingSidebar(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query)
            || editableWritingModuleName?.localizedCaseInsensitiveContains(query) == true
            || content.localizedCaseInsensitiveContains(query)
    }
}

struct NewWritingControl: View {
    let modules: [LampEditableModule]
    var icon = "square.and.pencil"
    let start: (String?) -> Void

    var body: some View {
        if modules.isEmpty {
            Button("New Writing", systemImage: icon) { start(nil) }
        } else {
            Menu("New Writing", systemImage: icon) {
                Button("New Writing in My Writing") { start(nil) }
                ForEach(modules) { module in
                    Button("New Writing in \(module.name)") { start(module.id) }
                }
            }
        }
    }
}

struct WritingDestination: Equatable {
    let id: LampExactID
    var module: LampExactID?
    /// A link's, to a writing an agent asked to start that Lamp hasn't made
    /// yet (`holdUntilMade`): one of its own for each click, so a click's
    /// wait never takes for its own a later click on the same link.
    var waitToken: UUID?
    /// Asked for by its chat, which is in its assistant.
    var showsAssistant = false
    /// Leaving Writing remembers the writing shown there over a link that
    /// waits, as it would over no request at all.
    var waitsToBeMade: Bool { waitToken != nil }

    /// For a link to a writing an agent has asked to start and Lamp hasn't
    /// made yet, held as `requested` (`DevotionalsView.takeRequestedDevotional`):
    /// takes in what agents asked for, then withdraws the request, if it is
    /// still this one, where the library doesn't hold the writing or the
    /// list can't have it (`LibraryModel.listsOwnWriting`), or where
    /// Writing is no longer showing (`stillInWriting`), made or not: no
    /// pane is there to take it, and it would jump to it when Writing is
    /// next shown. Otherwise the pane takes it, or a hand choice, a new
    /// draft or a newer link has taken its place.
    @MainActor
    func holdUntilMade(
        in requested: Binding<WritingDestination?>, model: LibraryModel, stillInWriting: () -> Bool
    ) async {
        await model.takeInRequestedWritings()
        let listed = await model.listsOwnWriting(id.string)
        // As things stand after the last wait.
        guard requested.wrappedValue == self, !listed || !stillInWriting() else { return }
        requested.wrappedValue = nil
    }
}

@MainActor
struct WritingFilters: Equatable {
    var query = ""
    var category: String?
    var series: String?
    var module: String?

    private func includesCategory(of row: LampDevotional) -> Bool {
        category == nil || LampWritingCategory.foldedKey(row.category) == LampWritingCategory.foldedKey(category)
    }

    private func includesSeries(of row: LampDevotional) -> Bool {
        series == nil || LampWritingSeries.foldedKey(row.seriesName) == LampWritingSeries.foldedKey(series)
    }

    private func matchesSearch(
        _ row: LampDevotional, needle: String, bodies: Set<WritingRowSummaries.Key>?
    ) -> Bool {
        needle.isEmpty || DevotionalsView.matchesWhatTheRowShows(row, needle)
            || bodies?.contains(WritingRowSummaries.Key(row)) == true
    }

    func includes(_ row: LampDevotional, needle: String, bodies: Set<WritingRowSummaries.Key>?) -> Bool {
        (module == nil || LampExactID.same(row.moduleID, module))
            && includesCategory(of: row) && includesSeries(of: row)
            && matchesSearch(row, needle: needle, bodies: bodies)
    }

    /// Keeps the series as `held` spells it, and drops one not there.
    mutating func keepSeries(from held: [String]) {
        guard let key = LampWritingSeries.foldedKey(series) else { return }
        series = held.first { LampWritingSeries.foldedKey($0) == key }
    }

    mutating func reveal(
        _ destination: WritingDestination, in writings: [LampDevotional],
        bodyMatches: Set<WritingRowSummaries.Key>?,
        precedes: (LampDevotional, LampDevotional) -> Bool = { _, _ in false }
    ) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let copies = writings.filter { LampExactID($0.id) == destination.id }
        // A moved writing, like a link with only an id, prefers the writer's
        // own copy. Otherwise keep a copy already in the list.
        let exact = copies.first { LampExactID($0.moduleID) == destination.module }
        guard let row = exact ?? copies.first(where: { $0.isEditable })
            ?? copies.first(where: { includes($0, needle: needle, bodies: bodyMatches) })
            ?? copies.first else { return }
        if !includesCategory(of: row) { category = nil }
        if !includesSeries(of: row) { series = nil }
        if !matchesSearch(row, needle: needle, bodies: bodyMatches) { query = "" }
        if !LampExactID.same(module, row.moduleID) { module = nil }
        // Selection by id opens the first matching row in the list's sort order.
        let remaining = query.isEmpty ? "" : needle
        if copies.count > 1, let first = copies.sorted(by: precedes).first(where: {
            includes($0, needle: remaining, bodies: bodyMatches)
        }), !LampExactID.same(first.moduleID, row.moduleID) {
            module = row.moduleID
        }
    }
}

struct DevotionalsView: View {
    /// What the search matches without reading a body: everything a row
    /// shows, which is short.
    static func matchesWhatTheRowShows(_ devotional: LampDevotional, _ needle: String) -> Bool {
        [
            devotional.title,
            devotional.subtitle,
            devotional.editableWritingModuleName,
            devotional.author,
            devotional.seriesName,
            devotional.summary,
        ]
        .compactMap { $0 }
        .contains { $0.localizedCaseInsensitiveContains(needle) }
            || devotional.tags.contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    static let moduleFilterTitle = "Module"

    @Environment(\.openWindow) private var openWindow
    /// The writing open in the editor, beside the list; nil while an
    /// installed writing is read, or none is chosen. The writer's own
    /// writing always opens here (always-edit plan, decision 1).
    @State private var editing: DevotionalEditorRequest?
    /// The writer's own writing shown read, because an editor in another
    /// window has it (`WritingPaneChoice.readOpenElsewhere`).
    @State private var openElsewhere: String?
    @State private var opening = WritingPaneOpening()
    @State private var openingWriting: WritingActivity?
    @State private var openingRows = OpeningRows()
    @State private var editorStarted: ContinuousClock.Instant?
    @State private var pendingDraft: DevotionalEditorRequest?
    @State private var quietTimer: Timer?
    /// The chosen writing, settled on, that could not open yet: it waits
    /// for an editor to let it go or a bar to lift. Only it is opened when
    /// that ends; a row the list is passing over waits its turn.
    @State private var blockedChoice: String?
    /// The writing asked for with its assistant, until its editor is told to
    /// show it. That editor may not have been made yet.
    @State private var assistantAsked: LampExactID?
    /// The writing the pane's editor last had open, kept past the editor:
    /// the editor can go before this section does, and its id with it.
    @State private var lastPaneWritingID: String?
    /// The window Writing is drawn in, for what Share and Export show once
    /// the writing is saved: the key window by then may be another.
    @State private var paneVisibility = PaneVisibility()
    @State private var editorFocus = WritingEditorFocusViews()
    private var layout: WritingInPlaceLayout {
        get { places.list.layout }
        nonmutating set { places.list.layout = newValue }
    }
    /// The editor's toolbar, declared here and kept from one writing to the
    /// next (`WritingEditorChrome`).
    @State private var editorChrome = WritingEditorChrome()
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("devotional.fontSize")
    private var devotionalFontSize = LampTextScale.writingReadingText.defaultValue
    @AppStorage("devotional.lineSpacing")
    private var devotionalLineSpacing = LampTextScale.writingReadingLineSpacing.defaultValue
    @AppStorage("devotional.typeface")
    private var devotionalTypeface = ProseTypeface.readerDefault
    @State private var selection: String?
    @AppStorage("writing.showsList") private var savedShowsList = true
    private var showsWritingList: Bool {
        get { places.list.isShown ?? savedShowsList }
        nonmutating set {
            places.list.isShown = newValue
            savedShowsList = newValue
        }
    }
    /// Whether the list, at its narrowest, fits beside an editor at its
    /// comfortable width, as `WritingColumns` last measured it
    /// (`WritingPaneRoom`).
    @State private var listFitsBesideAnEditor = true
    private var filters: WritingFilters {
        get { places.list.filters }
        nonmutating set { places.list.filters = newValue }
    }
    private var list: Bindable<WritingListState> { Bindable(places.list) }
    @AppStorage(LampReadingMode.defaultsKey) private var readingModeRawValue = LampReadingMode.silent.rawValue
    @AppStorage(LampReadingMode.silent.wordsPerMinuteKey)
    private var silentWordsPerMinute = LampReadingMode.silent.defaultWordsPerMinute
    @AppStorage(LampReadingMode.aloud.wordsPerMinuteKey)
    private var aloudWordsPerMinute = LampReadingMode.aloud.defaultWordsPerMinute
    @AppStorage("writing.sortOrder") private var sortOrderRawValue = WritingSortOrder.titleAscending.rawValue
    @AppStorage("writing.groupBy") private var groupByRawValue = WritingGroupBy.none.rawValue
    @State private var pendingDeletion = PendingDeletion()
    /// Find in the preview. The preview cannot be written to, so the bar it
    /// puts up offers Find and no Replace.
    @State private var previewFind = WritingFindController()
    /// The file being read beside the writing, by name, or nil for the
    /// writing itself. Cleared when another writing is shown, since a file
    /// belongs to the one it was kept beside.
    @State private var shownFileName: String?
    @State private var previewFinder = WritingPreviewFinder()
    /// The open writing's other files, beside its prose, with the writing
    /// they were read for, so another writing's are never shown under it.
    @State private var otherFiles: (writingID: String, files: [WorkspaceTextFileSnapshot])?
    @State private var presentationDecksByDevotionalID: [String: [LampPresentationDeck]] = [:]
    /// Which writings hold the query in their body, found off the main actor.
    private var bodyMatches: BodyMatches? {
        get { places.list.bodyMatches }
        nonmutating set { places.list.bodyMatches = newValue }
    }
    /// Come back to, and shown until another is chosen or the list is
    /// searched or filtered anew, though the list may not have it.
    @State private var returned: (writing: WritingRowSummaries.Key, under: WritingFilters)?
    private var rowSummaries: WritingRowSummaries { model.writings.summaries }

    /// A writing a search result asked for. Cleared once taken, so coming
    /// back to this section later does not jump to it again.
    @Binding var requestedWriting: WritingDestination?
    /// A new writing asked for from the menu or the palette. Taken and
    /// cleared, as a requested writing is.
    @Binding var requestedNewWriting: DevotionalEditorRequest?
    let showImporter: () -> Void
    let openReference: (Int) -> Void
    /// How Writing was left, the window's to keep: this view goes with the
    /// section.
    let places: WritingPlaces

    /// Edits the new writing asked for, and forgets the request.
    private func takeRequestedNewWriting() {
        guard opening.frame.stage != .ground, let request = requestedNewWriting else { return }
        requestedNewWriting = nil
        startDraft(request)
    }

    /// Selects the writing a search result named, and forgets the request.
    ///
    /// Taken rather than left standing: without clearing it, returning to
    /// this section days later would jump back to the same writing.
    ///
    /// Held until the writings are read, as the window can open from a link
    /// before they are, unless the writing is listed already: a save lists
    /// its own writing before the first read, and after a failed one. Another
    /// module's copy with the same id isn't the one asked for.
    ///
    /// Held too while an agent's request to start the writing waits, for a
    /// link given before Lamp has made it: until it is made and listed, or
    /// until the take-in the link began returns without it
    /// (`holdUntilMade`). A link is the person's own act, so it moves the
    /// pane when its writing comes, as any writing link does, from a
    /// writing open here too: that one is saved as it goes. Lamp never
    /// opens a writing over the caret by itself; this is not that.
    private func takeRequestedDevotional() {
        guard opening.frame.stage != .ground, let destination = requestedWriting else { return }
        let listed = model.devotionals.contains(where: {
            LampExactID($0.id) == destination.id
                && (destination.module ?? LampExactID($0.moduleID)) == LampExactID($0.moduleID)
        })
        guard listed
            || (model.writings.readState == .ready && !model.isWaitingToStart(destination.id.string))
        else { return }
        filters.reveal(destination, in: model.devotionals, bodyMatches: matchingBodies, precedes: devotionalPrecedes)
        // It may ask for another copy of the writing come back to, which
        // `choose` takes for the one chosen.
        returned = nil
        choose(destination.id.string)
        requestedWriting = nil
        assistantAsked = destination.showsAssistant ? destination.id : nil
        if opening.frame.stage == .editor { showAskedAssistant() }
    }

    /// Has the pane's own editor show its assistant, where that is the
    /// writing asked for with it.
    private func showAskedAssistant() {
        guard let asked = assistantAsked, let id = paneWritingID, LampExactID(id) == asked else { return }
        assistantAsked = nil
        NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
    }

    /// Shows the writing Writing was left with, whether or not the list, as
    /// it was left, still has it.
    private func comeBack() {
        guard opening.frame.stage != .ground, requestedWriting == nil, requestedNewWriting == nil,
              let left = places.left else { return }
        let copies = model.devotionals.filter { LampExactID($0.id) == left.id }
        // Another module's copy is another writing.
        let row = left.module == nil ? copies.first(where: \.isEditable) ?? copies.first
            : copies.first { LampExactID($0.moduleID) == left.module }
        // Not read yet, rather than deleted since.
        guard row != nil || model.writings.readState == .ready else { return }
        places.left = nil
        guard let row else { return }
        choose(row.id)
        returned = (WritingRowSummaries.Key(row), filters)
    }

    /// The writing come back to, while it is the one chosen.
    private var returnedWriting: LampDevotional? {
        guard let returned = returned?.writing, LampExactID.same(selection, returned.id.string) else { return nil }
        return model.devotionals.first { WritingRowSummaries.Key($0) == returned }
    }

    /// Changes a filter whose writings, or their spelling, have changed. The
    /// writing come back to stays: nobody filtered anew.
    private func tidyFilters(_ change: (inout WritingFilters) -> Void) {
        var tidied = filters
        change(&tidied)
        guard tidied != filters else { return }
        returned?.under = tidied
        filters = tidied
    }

    /// The search or a filter was changed: what it shows leads again, unless
    /// `tidyFilters` changed it.
    private func filtersChanged() {
        if returned?.under != filters { returned = nil }
        selectFirstIfNeeded()
    }

    private var trimmedQuery: String {
        filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingBodies: Set<WritingRowSummaries.Key>? {
        bodyMatches.flatMap { $0.query == trimmedQuery ? $0.rows : nil }
    }

    private var searchIsCurrent: Bool {
        bodyMatches.map { $0.query == trimmedQuery && $0.revision == model.devotionalsRevision } ?? false
    }

    /// Nothing is chosen, and the search shown is of the writings as they
    /// were: the first to open is the first it finds in them as they are.
    private var awaitsSearch: Bool {
        selection == nil && matchingBodies != nil && !trimmedQuery.isEmpty && !searchIsCurrent
    }

    /// The list as it is shown.
    ///
    /// Bodies are searched off the main actor and the answer kept in
    /// `bodyMatches`; this runs in `body`, on the thread taking keystrokes,
    /// so what it reads is the metadata a row draws. Searching every body
    /// here cost 37 ms at a thousand writings and 155 ms at four thousand,
    /// per keystroke and again on every autosave
    /// (`lamp-bible-core/Documentation/decisions/0004`).
    ///
    /// Matches found in a body are kept while a newer scan runs, so the list
    /// catches up rather than emptying and filling again. They are discarded
    /// as soon as the query changes, since they answer the old one.
    private var filteredDevotionals: [LampDevotional] {
        let needle = trimmedQuery
        let bodies = matchingBodies
        return model.devotionals.filter { filters.includes($0, needle: needle, bodies: bodies) }
            .sorted(by: devotionalPrecedes)
    }

    /// Reads every body for the query, away from the keystrokes, after the
    /// typing settles.
    private func findTheQueryInBodies() async {
        let needle = trimmedQuery
        guard !needle.isEmpty else {
            bodyMatches = nil
            return
        }
        // Come back to with nothing changed: the last search still holds.
        guard !searchIsCurrent else { return }
        #if DEBUG
        model.writings.summaries.testRecording?.bodySearches += 1
        #endif
        try? await Task.sleep(for: .milliseconds(150))
        #if DEBUG
        await model.writings.summaries.testRecording?.beforeBodySearch?()
        #endif
        guard !Task.isCancelled else { return }
        let writings = model.devotionals
        let revision = model.devotionalsRevision
        let found = await Task.detached(priority: .userInitiated) {
            Set(writings.lazy.filter { $0.content.localizedCaseInsensitiveContains(needle) }.map(WritingRowSummaries.Key.init))
        }.value
        guard !Task.isCancelled else { return }
        bodyMatches = BodyMatches(query: needle, revision: revision, rows: found)
    }

    #if DEBUG
    // Draw the list without mounting an editor or taking in agent requests.
    var listOnly = false
    var rowDrawn: ((String, WritingRowSummaries.Entry?) -> Void)? = nil

    /// Host the pane without registering a live editor, taking requests
    /// from other apps or starting a WebKit page.
    struct PaneProbe {
        let editor: (DevotionalEditorRequest) -> AnyView
        let committed: (WritingPaneOpening.Stage, (String) -> Void) -> Void
        var selected: ((LampDevotional?) -> Void)?
        var layingOutList: ((Binding<String?>) -> Void)?
        var choiceTime: ContinuousClock.Instant?
        var commands: ((WritingPaneOpening.Frame, () -> Void, () -> Void, Binding<String?>, () -> Void) -> Void)?
    }
    var paneProbe: PaneProbe? = nil
    #endif

    @ViewBuilder var body: some View {
        #if DEBUG
        if listOnly {
            let rows = filteredDevotionals
            writingList(writingListSections(from: rows), shown: rows.count)
        } else {
            writingSection
        }
        #else
        writingSection
        #endif
    }

    private var writingSection: some View {
        let stage = opening.frame.stage
        #if DEBUG || LAMP_MEASURE
        // A pooled page can be built before onChange reports the frame.
        // Mark the render itself, before building its list or editor.
        // A writing still saving on its way out leaves an empty pane
        // until its hold is released. That turn built no editor.
        if stage != .editor || editing != nil { rowSummaries.recording?.tally.mark(stage) }
        #endif
        let ground = stage == .ground
        let visibleDevotionals = ground ? [] : filteredDevotionals
        // Strictly what the list says is selected. Falling back to the first entry
        // put a document in the preview that no row was highlighting, and pointed
        // the Present button at it too.
        let selectedDevotional = returnedWriting ?? visibleDevotionals.first { LampExactID.same($0.id, selection) }
        let listSections = ground ? [] : writingListSections(from: visibleDevotionals)
        let preparing = pendingDraft != nil || selectedDevotional?.isEditable == true
        let toolbar = editing != nil || (stage == .toolbar && preparing)
        let covered = stage != .editor
        let reservesEditor = editing != nil || ground || stage == .list || (covered && preparing)

        return Group {
            if !ground, model.devotionals.isEmpty, editing == nil, pendingDraft == nil, !awaitsNewWriting {
                WritingEmptyState(newWriting: beginEditing)
            } else {
                // Columns as Books lays them out: a list of a width the
                // reader set, kept, beside the page. In an HSplitView the list
                // shrank when a click on its empty space cleared the
                // selection and the page beside it changed.
                WritingColumns(
                    preferredListWidth: list.width,
                    showsList: layout.showsList(saved: showsWritingList),
                    isEditing: reservesEditor,
                    listFloats: reservesEditor && !layout.hasRoomForList,
                    roomChanged: { fits in
                        listFitsBesideAnEditor = fits
                        measureRoom(reservesEditor)
                    }
                ) {
                    if ground {
                        Color.clear
                    } else {
                        writingList(listSections, shown: visibleDevotionals.count)
                    }
                } pane: {
                    if let request = editing {
                        paneEditor(request)
                            .id(LampExactID(request.editorIdentity))
                            .writingEditorFocus(editorFocus)
                            // Show the window's own ground. Keeping the editor
                            // here keeps its toolbar and its page until handoff.
                            .opacity(covered ? 0 : 1)
                            .disabled(covered)
                            .allowsHitTesting(!covered)
                            .accessibilityHidden(covered)
                            .environment(editorChrome)
                            .environment(\.writingPlaces, places)
                            .environment(\.writingEditorMinimumWidth, nil)
                            .environment(\.writingEditorStarted, editorStarted)
                            .onPreferenceChange(WritingAssistantOpenKey.self) { open in
                                withAnimation(.lampPaneReveal) { layout.setAssistantOpen(open) }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(2)
                    } else if covered {
                        Color.clear
                    } else if let devotional = selectedDevotional,
                              !devotional.isEditable || openElsewhere == devotional.id {
                        devotionalDetail(devotional, in: listSections)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(2)
                    } else if selectedDevotional != nil || awaitsNewWriting || awaitsSearch {
                        // The writer's own, its editor not open yet: the
                        // bare ground, never the read view, so choosing it
                        // does not flash a page it never shows.
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(2)
                    } else {
                        // There are results — none is chosen. A "no results"
                        // message here would contradict the list beside it.
                        ContentUnavailableView {
                            Label("No Writing Selected", systemImage: LampLibraryPlace.writing.systemImage)
                        } description: {
                            Text("Choose a writing in the list, or start a new one.")
                        } actions: {
                            NewWritingControl(modules: model.editableWritingModules, start: beginEditing)
                                .buttonStyle(.lampProminent)
                        }
                        // Claims the pane the way the detail view does.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(2)
                    }
                }
                // The list's search and the editor's rows meet across it
                // (`WritingPaneRows`).
                .sharesWritingPaneRows()
                // `showsWritingList` is kept in defaults, and a defaults
                // change is published outside the `withAnimation` that made
                // it — so the list appeared and vanished without moving,
                // however the toggle was written. See
                // `Animation.lampPaneReveal`.
                .animation(
                    .lampPaneReveal,
                    value: layout.showsList(saved: showsWritingList)
                )
            }
        }
        .navigationTitle("Writing")
        // Go's step pair, whatever the pane shows: a held key goes on
        // stepping while the next writing's editor waits to open.
        .modifier(TakesSteps(steps: .init(.writing, ends(in: listSections))) { step(forward: $0, in: listSections) })
        .modifier(WritingEditorChrome.OffersWriting(chrome: editorChrome, covered: covered || !toolbar))
        .reportsVisibility(to: paneVisibility)
        .toolbar {
            // Beside the window's own sidebar button, whatever the pane
            // shows: the two hide the sections and the list.
            ToolbarItem(placement: .navigation) {
                listToggle
            }
            if toolbar {
                // No Done: the writer's own writing is always edited here,
                // and choosing another row is the way to it.
                WritingEditorToolbar(chrome: editorChrome, done: nil, covered: covered)
            }
            if toolbar, let open = openWriting ?? selectedDevotional {
                ToolbarItem { openWritingMenu(open, in: listSections, covered: covered) }
            }
        }
        // Outside the toolbar, so its own button sees it as the editor's do.
        .toolbarLabelsFit(from: toolbar ? ToolbarLabelFit.writingEditor : ToolbarLabelFit.writingList)
        .confirmationDialog(
            "Delete this writing?",
            isPresented: Binding(
                get: { pendingDeletion.writing != nil },
                set: { if !$0 { pendingDeletion = .init() } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion.writing
        ) { devotional in
            Button("Delete", role: .destructive) { delete(devotional) }
            Button("Cancel", role: .cancel) { pendingDeletion = .init() }
        } message: { _ in
            Text(deletionWarning)
        }
        .onChange(of: opening.frame, initial: true) { _, frame in
            #if DEBUG || LAMP_MEASURE
            LampMeasure.writingStage(frame.stage, selection: selection)
            #endif
            #if DEBUG
            if frame.stage == .editor { paneProbe?.selected?(selectedDevotional) }
            if frame.stage == .list || frame.stage == .highlight, let layout = paneProbe?.layingOutList {
                let binding = listSelection
                onNextIdle { _ in layout(binding) }
            }
            #endif
            observeCommit(of: frame)
        }
        .onChange(of: reservesEditor) { _, reserves in measureRoom(reserves) }
        #if DEBUG || LAMP_MEASURE
        .onChange(of: ground) { _, bare in
            guard !bare else { return }
            LampMeasure.writingListAppeared(LampMeasure.ListControls(
                // Those a choice opens in the editor: the row shown for an
                // id is the first listed (`open`).
                writingCount: { model.devotionals.count },
                editableIDs: {
                    let visible = filteredDevotionals
                    var firstOfID: [LampExactID: LampDevotional] = [:]
                    for row in visible where firstOfID[LampExactID(row.id)] == nil {
                        firstOfID[LampExactID(row.id)] = row
                    }
                    return writingListSections(from: visible).flatMap(\.devotionals).filter { row in
                        row.isEditable && firstOfID[LampExactID(row.id)] == row
                    }.map(\.id)
                },
                select: { choose($0) },
                openID: { paneWritingID },
                revision: { model.devotionalsRevision }
            ))
        }
        #endif
        .onChange(of: requestedWriting) { _, _ in takeRequestedDevotional() }
        .onChange(of: requestedNewWriting) { _, _ in takeRequestedNewWriting() }
        .onChange(of: model.writings.readState) { _, _ in
            takeRequestedDevotional()
            if places.left != nil {
                comeBack()
                selectFirstIfNeeded()
            }
        }
        .onChange(of: model.devotionals) { _, _ in
            // Not the module: its writings can be listed before it is.
            dropGoneCategory()
            takeUpNewWriting()
            takeRequestedDevotional()
            comeBack()
            selectFirstIfNeeded()
        }
        .onChange(of: places.newWriting) { _, _ in
            takeUpNewWriting()
            selectFirstIfNeeded()
        }
        .onChange(of: model.writingModuleIDs) { _, _ in dropGoneFilters() }
        .onChange(of: filters.query) { _, _ in filtersChanged() }
        // And again when the bodies have been read: a query that matches no
        // title finds nothing at first, so the selection was cleared and the
        // rows then arrived with the preview still saying nothing was chosen.
        // Found by a Codex review.
        .onChange(of: bodyMatches) { _, _ in selectFirstIfNeeded() }
        // Nothing else says the assistant has gone when its editor goes.
        // And the selection is looked at again: a search or filter changed
        // while an editor was open leaves it alone (`selectFirstIfNeeded`).
        // Found by a Codex review.
        .onChange(of: editing == nil) { _, reading in
            guard reading else { return }
            returned = nil
            layout.setAssistantOpen(false)
            guard opening.frame.stage == .editor else { return }
            selectFirstIfNeeded()
            // Still chosen and the writer's own: opened again, or shown read
            // where another window has it; a Delete's bar leaves it be.
            if let selection, LampExactID.same(selection, selectedDevotional?.id),
               selectedDevotional?.isEditable == true, blockedChoice == nil {
                opening.request()
            }
        }
        .onAppear {
            if places.list.isShown == nil { places.list.isShown = savedShowsList }
        }
        .onDisappear {
            places.list.leave()
            // Keep the displayed copy. A draft may first save as the editor
            // leaves, before there is a row to supply its module.
            let chosen = opening.frame.stage == .highlight ? selection : nil
            // Over a link still waiting too: it lets go once no pane is here.
            if let id = chosen ?? lastPaneWritingID ?? selection,
               requestedWriting == nil || requestedWriting?.waitsToBeMade == true {
                // An editor's is the writer's own, whichever copy is listed.
                let row = chosen == nil && lastPaneWritingID != nil
                    ? model.devotionals.first { $0.isEditable && LampExactID.same($0.id, id) } : selectedDevotional
                let module = row.flatMap { LampExactID.same($0.id, id) ? LampExactID($0.moduleID) : nil }
                places.left = WritingDestination(id: LampExactID(id), module: module)
            }
            quietTimer?.invalidate()
            openingWriting = nil
            opening.leave()
            openingRows = OpeningRows()
            pendingDraft = nil
            blockedChoice = nil
            editing = nil
        }
        // An editor reporting its first save or a recovered id already
        // shows the text. Update only the highlight, without a new opening.
        .onChange(of: paneWritingID) { old, id in
            lastPaneWritingID = id ?? (editing == nil ? nil : lastPaneWritingID)
            places.known = id.map { LampExactID($0) }
            if let id, let editing, LampExactID.same(selection, old),
               !LampExactID.same(id, editing.devotionalID) {
                openingWriting = nil
                selection = id
            }
        }
        // What kept the chosen writing from opening has ended: another
        // window let it go, its last save landed, or a Delete's bar lifted.
        .onReceive(NotificationCenter.default.publisher(for: WritingChatTurns.mayOpenNotification)) { note in
            guard let id = note.object as? String, let blocked = blockedChoice, opening.frame.stage == .editor,
                  LampExactID(id) == LampExactID(blocked), LampExactID.same(selection, blocked) else { return }
            opening.request()
        }
        // The same id, now another row: a filter can swap an installed
        // copy for the writer's own of that id, and the selection stays.
        .onChange(of: ChosenRow(id: selection, isEditable: selectedDevotional?.isEditable)) { old, new in
            // Only when a row shown takes its place: a row gone from the
            // filter, as a saved title can take it, leaves the editor be.
            guard opening.frame.stage == .editor, old.id == new.id, new.id != nil, new.isEditable != nil else { return }
            editorFocus.resignFirstResponderInside()
            opening.request()
        }
        .onChange(of: filters.category) { _, _ in filtersChanged() }
        .onChange(of: filters.module) { _, _ in filtersChanged() }
        .onChange(of: filters.series) { _, _ in filtersChanged() }
        // A series renamed or emptied away takes its filter with it, or the
        // list would stand empty under a menu with nothing to untick.
        .onChange(of: ground ? [] : devotionalSeries) { _, series in
            tidyFilters { $0.keepSeries(from: series) }
        }
        .task(id: ground) {
            if !ground { await monitorLinkedPresentationDecks() }
        }
        // Writings an agent in another app asked for turn up here, which is
        // where the reader will look for them.
        .task(id: ground) {
            guard !ground else { return }
            #if DEBUG
            if paneProbe != nil { return }
            #endif
            await model.takeInRequestedWritings()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            StartedWritingNotice()
                .padding(.horizontal, 12)
                .padding(.top, model.startedWritingMessage == nil ? 0 : 8)
        }
    }

    /// The list's button, named while the toolbar has room.
    private var listToggle: some View {
        let shown = layout.showsList(saved: showsWritingList)
        return Button {
            withAnimation(.lampPaneReveal) {
                layout.toggleList(saved: &showsWritingList)
            }
        } label: {
            Label("List", systemImage: "sidebar.squares.left")
        }
        .fittingToolbarLabel()
        .help(shown ? "Hide Writing List" : "Show Writing List")
        .accessibilityLabel(shown ? "Hide Writing List" : "Show Writing List")
        .accessibilityValue(shown ? "Shown" : "Hidden")
    }

    /// Looks again at whether the list fits beside an editor. Reading needs
    /// no room: only an editor asks for a width.
    private func measureRoom(_ reservesEditor: Bool) {
        let room = !reservesEditor || listFitsBesideAnEditor
        // Written only when it changes: this view filters and groups the
        // whole library each time it is drawn.
        if room != layout.hasRoomForList { layout.setHasRoomForList(room) }
    }

    /// Module and series filters in one menu, over the list it narrows.
    /// As two pop-ups reading "All Categories" and "All Modules" they
    /// were the widest pills in a crowded toolbar. Each part is offered only
    /// where there is a choice to make; the line beside it names what is
    /// shown.
    private func filterMenu(
        collections: [(id: String, name: String)], series: [String]
    ) -> some View {
        Menu {
            if collections.count > 1 || filters.module != nil {
                Picker(Self.moduleFilterTitle, selection: list.filters.module) {
                    Text("All Modules").tag(String?.none)
                    ForEach(collections, id: \.id) { collection in
                        Text(collection.name).tag(Optional(collection.id))
                    }
                }
                .pickerStyle(.inline)
                .accessibilityLabel("Filter writing by module")
            }
            if !series.isEmpty {
                Picker("Series", selection: list.filters.series) {
                    Text("All Series").tag(String?.none)
                    ForEach(series, id: \.self) { name in
                        Text(name).tag(Optional(name))
                    }
                }
                .pickerStyle(.inline)
                .accessibilityLabel("Filter writing by series")
            }
        } label: {
            Label(
                "Filter",
                systemImage: filters.module == nil && filters.series == nil
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
        }
        .lampMenu()
        // Icon alone, in a list header beside a bare +: the compact
        // footprint, still fully rounded like every other Lamp control.
        .controlSize(.small)
        .accessibilityLabel("Filter writing")
        .help("Show one module or series of writing")
    }

    /// The collection and the series being shown, or nil when the filter
    /// shows everything.
    private func filterSummary(collections: [(id: String, name: String)]) -> String? {
        var parts: [String] = []
        if let moduleFilter = filters.module, let collection = collections.first(where: { $0.id == moduleFilter }) {
            parts.append(collection.name)
        }
        if let seriesFilter = filters.series { parts.append(seriesFilter) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Sorting and grouping in one menu: two unlabelled pills beside each
    /// other were two more symbols to decode in an already busy toolbar.
    private var arrangeMenu: some View {
        Menu("Sort and Group", systemImage: "arrow.up.arrow.down") {
            Section("Sort By") {
                sortItems
            }
            Section("Group By") {
                groupItems
            }
        }
        .lampMenu()
        // Icon alone, in a list header beside a bare +: the compact
        // footprint, still fully rounded like every other Lamp control.
        .controlSize(.small)
        .accessibilityLabel("Sort and group writing")
        .help("Sort and group writing")
    }

    @ViewBuilder
    private var sortItems: some View {
            ForEach(WritingSortOrder.allCases) { option in
                Button {
                    sortOrderRawValue = option.rawValue
                } label: {
                    if sortOrder == option {
                        Label(option.rawValue, systemImage: "checkmark")
                    } else {
                        Text(option.rawValue)
                    }
                }
            }
    }

    @ViewBuilder
    private var groupItems: some View {
            ForEach(WritingGroupBy.allCases) { option in
                Button {
                    groupByRawValue = option.rawValue
                } label: {
                    if groupBy == option {
                        Label(option.rawValue, systemImage: "checkmark")
                    } else {
                        Text(option.rawValue)
                    }
                }
            }
    }

    /// The list as Books draws its own: an inset list, its groups under
    /// the list's own section headers, and the selection the system draws.
    /// Before, this list drew its rules and headings itself, and so looked
    /// unlike every other list in the app.
    private func writingList(
        _ listSections: [WritingListSection], shown: Int
    ) -> some View {
        VStack(spacing: 0) {
            // The search on a row of its own, at the height of the editor's
            // format bar and the assistant's header: while a writing is
            // edited the three stand side by side, and a list header that
            // held everything ran its rule well below theirs.
            searchField
                .padding(.horizontal, 14)
                .frame(height: LampMetrics.paneHeaderHeight)
                .writingPaneRow(.list, 0)
            Divider()
            writingListHeader(shown: shown)
            Divider()
            writingListRows(listSections)
        }
        .onAppear { rowSummaries.prepareMissing(model.devotionals) }
        // The query, and the writings it is asked of: a new letter or a save
        // starts the scan again, and `task(id:)` cancels the one in flight.
        .task(id: BodySearchKey(query: trimmedQuery, revision: model.devotionalsRevision)) {
            await findTheQueryInBodies()
        }
    }

    /// Over the list, what acts on it: the categories to show, as chips with
    /// their counts, then how many are shown, how they are arranged, and a
    /// new one. In the window's toolbar they sat over the page, not the list.
    private func writingListHeader(shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Counted in one pass over the writings, and the number shown
            // handed in from the body, which has the filtered list in hand.
            // Each chip used to filter the whole list for its own count, and
            // the line under them filtered it again — so a header over four
            // thousand writings ran the filter once per category and twice
            // more, on the thread taking keystrokes.
            let counts = devotionalCategoryCounts
            let categories = counts.order
            // And a filter in use can always be cleared.
            if categories.count > 1 || filters.category != nil {
                // One line that scrolls, not a row that wraps: wrapped, the
                // last chip sat alone on a line of its own.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        categoryChip(title: "All", count: model.devotionals.count, category: nil)
                        ForEach(categories, id: \.self) { category in
                            categoryChip(
                                title: LampWritingCategory.displayName(category) ?? category,
                                count: counts.byCategory[LampWritingCategory.foldedKey(category)] ?? 0,
                                category: category
                            )
                        }
                    }
                }
                // A fade at the edge, so a chip running past it reads as more
                // to scroll to rather than cut off.
                .mask(
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                    }
                )
            }
            // Each grouped once here, for the menu and the line beside it:
            // the header is drawn again at every save.
            let collections = devotionalCollections
            let series = devotionalSeries
            HStack(spacing: 10) {
                Text(countLine(shown: shown, filtered: filterSummary(collections: collections)))
                    .font(.system(size: LampMetrics.listCaptionSize))
                    .foregroundStyle(Color.lampSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if collections.count > 1 || filters.module != nil || !series.isEmpty {
                    filterMenu(collections: collections, series: series)
                        .labelStyle(.iconOnly)
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                }
                arrangeMenu
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                NewWritingControl(modules: model.editableWritingModules, icon: "plus", start: beginEditing)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Create new writing")
            }
            .font(.system(size: 14))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// How many writings are shown, and from what the filter keeps.
    private func countLine(shown: Int, filtered: String?) -> String {
        let count = shown == 1 ? "1 writing" : "\(shown) writings"
        guard let filtered else { return count }
        return "\(count) · \(filtered)"
    }

    /// Over the list it searches. In the window's toolbar, far to the right,
    /// it read as searching the page beside it, or the whole library.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search writing", text: list.filters.query)
                .textFieldStyle(.plain)
            if !filters.query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { filters.query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.lampTileFill))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.lampCardStroke))
    }

    private func categoryChip(title: String, count: Int, category: String?) -> some View {
        let isChosen = LampWritingCategory.foldedKey(filters.category) == LampWritingCategory.foldedKey(category)
            || (category == nil && filters.category == nil)
        return Button {
            filters.category = category
        } label: {
            Text("\(title) \(Text("\(count)").foregroundStyle(Color.lampSecondaryText))")
                .lampFilterChip(isChosen: isChosen, compact: true)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder
    private func writingListRows(_ listSections: [WritingListSection]) -> some View {
        if listSections.allSatisfy({ $0.devotionals.isEmpty }) {
            // Under the search that found nothing, which stays to be changed.
            ContentUnavailableView.search(text: filters.query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            writingListTable(listSections)
        }
    }

    // List can clear its selection while laying out rows. Keep a pending
    // choice until it opens. Another non-nil choice always supersedes it.
    private var listSelection: Binding<String?> {
        Binding(get: { selection }, set: { id in
            if id == nil, opening.frame.stage != .editor { return }
            // Nor is a writing the list doesn't have the list's to clear.
            if id == nil, let shown = returnedWriting, !filteredDevotionals.contains(shown) { return }
            choose(id)
        })
    }

    private func writingListTable(_ listSections: [WritingListSection]) -> some View {
        List(selection: listSelection) {
            ForEach(listSections) { section in
                // Always in a section: an inset list draws its row rules
                // only inside one, and Books' rows have them.
                if let title = section.title {
                    Section {
                        devotionalRows(section.devotionals)
                    } header: {
                        // Unruled: a heading pinned at the top gets the
                        // system's full-width line, and its own rule drew a
                        // second just over it (owner, 2026-12-09).
                        Text(title).listRowSeparator(.hidden)
                    }
                } else {
                    Section { devotionalRows(section.devotionals) }
                }
            }
        }
        // Inset, as Books' list is: a sidebar list draws under the toolbar.
        .listStyle(.inset)
        .background(WritingListScroll(list: places.list))
        // A `List` paints a ground of its own, which covered the pane's step
        // from the rows down and left only the header above them carrying it.
        // The pane behind decides the colour; the rows just sit on it.
        .scrollContentBackground(.hidden)
    }

    private func devotionalRows(_ devotionals: [LampDevotional]) -> some View {
        ForEach(devotionals) { devotional in
            devotionalRow(devotional)
        }
    }

    private func devotionalRow(_ devotional: LampDevotional) -> some View {
        var row = WritingListRow(
            devotional: devotional, summary: rowSummaries.slot(for: devotional),
            summaries: rowSummaries, openingRows: openingRows,
            readingMode: readingMode, wordsPerMinute: readingWordsPerMinute,
            deckCount: presentationDecks(for: devotional).count
        )
        #if DEBUG
        row.rowDrawn = rowDrawn
        #endif
        return row.equatable()
            // Ruled between rows, as Books' list is.
            .listRowSeparator(.visible)
            .tag(devotional.id)
            .lampListRow(isSelected: LampExactID.same(selection, devotional.id))
            // Explicitly adopt the clicked row. The former simultaneous double-click
            // recognizer competed with List's native selection, leaving keyboard
            // navigation working while pointer clicks failed to update the preview.
            .onTapGesture {
                choose(devotional.id)
            }
            .contextMenu {
                Button("Present", systemImage: "play.rectangle") { output.present(devotional) }
                presentationActions(for: devotional)
                Divider()
                shareControl(devotional)
                if devotional.isEditable {
                    Divider()
                    exportAction(devotional)
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        askToDelete(devotional)
                    }
                }
            }
    }

    @ViewBuilder
    private func presentationActions(for devotional: LampDevotional) -> some View {
        let decks = presentationDecks(for: devotional)
        if decks.count > 1 {
            Menu("Open Deck", systemImage: LinkedPresentationDeckLookup.systemImage) {
                ForEach(decks) { deck in
                    Button(deck.title) { output.openDeck(deck.id, for: devotional) }
                }
            }
        } else if let deck = decks.first {
            Button("Open Deck", systemImage: LinkedPresentationDeckLookup.systemImage) {
                output.openDeck(deck.id, for: devotional)
            }
        } else {
            Button("Build Deck", systemImage: LinkedPresentationDeckLookup.systemImage) {
                output.openDeck(nil, for: devotional)
            }
        }
    }

    private func devotionalDetail(_ devotional: LampDevotional, in sections: [WritingListSection]) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                previewStrip(devotional, in: sections)
                Divider()
                if previewFind.isVisible {
                    WritingFindBar(controller: previewFind)
                    Divider()
                }
                devotionalDocument(devotional)
            }
            .onChange(of: previewFinder.scrollTo) { _, request in
                guard let request else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(
                        DevotionalPreviewBlockAnchor(index: request.block),
                        anchor: .center
                    )
                }
            }
        }
        // ⌘F finds in the preview whatever in the window has focus. A
        // focused value counted only while something inside the preview had
        // keyboard focus, and read-only text rarely does: with the writing
        // list focused beside it, Find was disabled and ⌘F did nothing. The
        // preview exists only while Writing is shown, so this cannot reach
        // another section. It is read-only, so Find and Replace stays
        // unavailable rather than opening a bar whose Replace does nothing.
        .focusedSceneValue(\.writingFind, previewFind)
        // Moving to another writing keeps the query — it is the same bar — and
        // the new text is searched as it is rendered, because the preview
        // hands the finder its runs every time it draws.
        .onAppear { previewFind.attach(previewFinder) }
        .modifier(TakesWritingRows(read: menuWriting(read: devotional)) { output.choose($0, for: devotional, decks: presentationDecks(for: devotional)) })
    }

    /// The writing read here as the Writing menu has it, by what the strip
    /// over it offers.
    private func menuWriting(read devotional: LampDevotional) -> LampMenuContext.Writing {
        var shown = LampMenuContext.Writing(id: LampMenuBar.writingKey(module: devotional.moduleID, id: devotional.id))
        shown.isEditing = false
        shown.isEditedElsewhere = devotional.isEditable
        shown.canExport = WritingOutput.canExport(module: devotional.moduleID)
        shown.canBuildDeck = true
        shown.decks = presentationDecks(for: devotional).map { .init(id: $0.id, title: $0.title) }
        return shown
    }

    @ViewBuilder
    private func previewSteps(in sections: [WritingListSection]) -> some View {
        let neighbours = previewNeighbours(of: selection, in: sections)
        Button("Previous Writing", systemImage: "chevron.left") {
            step(forward: false, in: sections)
        }
        .labelStyle(.iconOnly)
        .disabled(neighbours.previous == nil)
        Button("Next Writing", systemImage: "chevron.right") {
            step(forward: true, in: sections)
        }
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .labelStyle(.iconOnly)
        .disabled(neighbours.next == nil)
    }

    /// The writing's own actions, over it, as Books puts a section's over
    /// the page: step through the list, then edit, share, set the type, and
    /// the rest. The window's toolbar keeps what acts on the list.
    private func previewStrip(_ devotional: LampDevotional, in sections: [WritingListSection]) -> some View {
        HStack(spacing: 14) {
            previewSteps(in: sections)
            Spacer()
            if shownFileName == nil {
                RequestStudyPinButton(item: devotional.writingPin)
                    .labelStyle(.titleAndIcon)
            }
            // The writer's own writing is read here only while another
            // window's editor has it: the way to that editor.
            if devotional.isEditable {
                Button("Show Editor Window", systemImage: "macwindow") {
                    OpenWritingEditors.bringForward(devotional.id)
                }
                .labelStyle(.titleAndIcon)
                .help("Bring forward the window where this writing is open")
            }
            // Over the writing it acts on: in the window's toolbar it sat
            // apart from the other things one does with it. Named: its
            // figure-at-a-screen symbol, alone, read as a person rather than
            // as presenting.
            Button("Present", systemImage: "play.rectangle") { output.present(devotional) }
            .labelStyle(.titleAndIcon)
            .help("Present this writing")

            shareControl(devotional)
                .labelStyle(.iconOnly)
                .help("Share this writing as Markdown")

            TextSizeMenu(
                fontSize: $devotionalFontSize,
                lineSpacing: $devotionalLineSpacing,
                typeface: $devotionalTypeface,
                defaultTypeface: ProseTypeface.readerDefault,
                fontScale: .writingReadingText,
                lineSpacingScale: .writingReadingLineSpacing,
                help: "Adjust the reading typeface, text size, and line spacing",
                isInViewMenu: true
            )

            Menu("More", systemImage: "ellipsis.circle") {
                presentationActions(for: devotional)
                if devotional.isEditable {
                    Divider()
                    exportAction(devotional)
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        askToDelete(devotional)
                    }
                }
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Deck, export, and delete")
        }
        .buttonStyle(.borderless)
        // The same size and shade as the book reader's strip.
        .font(.system(size: 14.5))
        .foregroundStyle(.primary.opacity(0.78))
        .padding(.horizontal, 14)
        .frame(height: 42)
        .modifier(OffersPin(item: shownFileName == nil ? devotional.writingPin : nil, shown: devotional.writingPin.id))
    }

    /// The writings either side of this one, in the list's order.
    private func previewNeighbours(
        of id: String?, in sections: [WritingListSection]
    ) -> (previous: String?, next: String?) {
        let ids = sections.flatMap { $0.devotionals.map(\.id) }
        guard let index = ids.firstIndex(where: { LampExactID.same($0, id) }) else { return (nil, nil) }
        return (
            index > ids.startIndex ? ids[index - 1] : nil,
            index + 1 < ids.endIndex ? ids[index + 1] : nil
        )
    }

    /// What kind of writing this is, over its title, as "Chapter 2" is over
    /// a book section's: its series where it has one, else its category.
    private func previewEyebrow(_ devotional: LampDevotional) -> String? {
        if let series = LampWritingSeries.name(devotional.seriesName) { return series }
        return LampWritingCategory.displayName(devotional.category)
    }

    private func devotionalDocument(_ devotional: LampDevotional) -> some View {
        // The writing is drawn by the editor's own page, read-only, so it
        // reads exactly as it does while it is written and carries the
        // page's review marks and footnotes. A web view scrolls itself and
        // has no height of its own, so what is not the writing sits above it
        // rather than scrolling with it — and sits in as little room as it
        // can, because every point it takes is a point off the reading.
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                // One line above the writing's name: what it is, who wrote
                // it, when, how long it takes, and what else is kept beside
                // it. The row has to exist for the category anyway.
                WrappingRow(spacing: 12) {
                    if let eyebrow = previewEyebrow(devotional) {
                        Text(eyebrow.uppercased())
                            .font(.system(size: 12, weight: .semibold))
                            .tracking(1.4)
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                    detailMetadata(devotional)
                    previewFilesMenu(devotional)
                }

                // Wrapped and never cut, as tall as it needs at the width it
                // is given, but asking nothing of a window measuring how
                // small it may go (`wrapsAtFullHeight`).
                Text(devotional.title)
                    .font(.system(
                        size: max(devotionalFontSize * 1.8, 30),
                        weight: .bold,
                        design: devotionalTypeface.design
                    ))
                    .wrapsAtFullHeight()
                if let subtitle = devotional.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(
                            size: max(devotionalFontSize * 1.15, 18),
                            design: devotionalTypeface.design
                        ))
                        .foregroundStyle(.secondary)
                }
            }
            // In the page's own column, so the name lines up with the
            // writing under it and has the room the writing has. In a
            // narrower column of its own, a name a few points wider than it
            // was broken in two well short of the page's edge, since a
            // title's lines are balanced (owner, 2026-11-26).
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TipTapEditorCoordinator.readingPageSideInset)
            .frame(maxWidth: TipTapEditorCoordinator.writingPageWidth)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)

            Divider()

            // Without this an unwritten draft is a title over a divider over
            // nothing, which reads as a rendering failure.
            if shownFileName == nil, !Self.hasWriting(devotional) {
                emptyDraftState(devotional)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                devotional.readingPage(
                    root: model.library.rootURL, size: devotionalFontSize, typeface: devotionalTypeface,
                    text: shownFileText(of: devotional), isVisible: true
                ) { coordinator in
                    previewFind.attach(coordinator)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: devotional.id) { await monitorOtherFiles(of: devotional.id) }
        .onChange(of: devotional.id) { _, _ in shownFileName = nil }
    }

    /// What else is kept beside a writing, as a menu: the writing itself
    /// first, then each file. Chosen, a file is read in the same page the
    /// writing is, as the phone opens them (iOS 38ed0a8).
    @ViewBuilder
    private func previewFilesMenu(_ devotional: LampDevotional) -> some View {
        let files = otherFiles(of: devotional)
        if !files.isEmpty {
            let titles = WorkspaceDocumentTitle.titles(
                for: files.map { $0.url.lastPathComponent }
            )
            Menu {
                // The writing itself is what the editor calls it, so the
                // menu reads as its tabs do rather than inventing a name.
                Button {
                    shownFileName = nil
                } label: {
                    Label("Main Prose", systemImage: shownFileName == nil ? "checkmark" : "")
                }
                Divider()
                ForEach(files) { file in
                    let name = file.url.lastPathComponent
                    let title = titles[name] ?? WorkspaceDocumentTitle.formatted(name)
                    Button {
                        shownFileName = name
                    } label: {
                        Label(
                            Self.isBlank(file.contents) ? "\(title) — empty" : title,
                            systemImage: shownFileName == name ? "checkmark" : ""
                        )
                    }
                }
            } label: {
                Text(shownFileTitle(of: devotional) ?? "Main Prose")
            }
            .lampMenu()
            // A row's control, so the small size the vocabulary gives a row,
            // set in the row's own type, and sitting on its text's baseline
            // rather than on its own box's.
            .controlSize(.small)
            .font(.callout)
            .fixedSize()
        }
    }

    /// What the file being read is called, the way the editor's tabs call
    /// it, or nil when the writing itself is being read.
    private func shownFileTitle(of devotional: LampDevotional) -> String? {
        guard let shownFileName else { return nil }
        let files = otherFiles(of: devotional).map { $0.url.lastPathComponent }
        return WorkspaceDocumentTitle.titles(for: files)[shownFileName]
            ?? WorkspaceDocumentTitle.formatted(shownFileName)
    }

    /// The Markdown the page shows: the writing, or the file chosen.
    private func shownFileText(of devotional: LampDevotional) -> String {
        guard let shownFileName else { return devotional.displayMarkdown }
        let file = otherFiles(of: devotional).first { $0.url.lastPathComponent == shownFileName }
        return file?.contents ?? devotional.displayMarkdown
    }

    /// Whether a writing has anything to read, as against a draft with only
    /// a title.
    private static func hasWriting(_ devotional: LampDevotional) -> Bool {
        !devotional.displayMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The other files read for this writing, and none while another's are
    /// still the ones held.
    private func otherFiles(of devotional: LampDevotional) -> [WorkspaceTextFileSnapshot] {
        otherFiles?.writingID == devotional.id ? otherFiles?.files ?? [] : []
    }

    /// Keeps the open writing's other files current, as the assistant or the
    /// editor changes them. Read off the main thread, and published only when
    /// they differ.
    @MainActor
    private func monitorOtherFiles(of writingID: String) async {
        let rootURL = model.library.rootURL
        while !Task.isCancelled {
            // Found off the main thread too: finding the workspace may move
            // an earlier library's folder first.
            let files = await Task.detached(priority: .utility) {
                let workspace = DevotionalAgentWorkspaceFiles.workspaceURL(
                    libraryRootURL: rootURL, devotionalID: writingID
                )
                return (try? DevotionalAgentWorkspaceFiles.companions(in: workspace)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            if otherFiles?.writingID != writingID || otherFiles?.files != files {
                otherFiles = (writingID, files)
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    @ViewBuilder
    private func emptyDraftState(_ devotional: LampDevotional) -> some View {
        // Work in them, not only files: an empty outline is not work so far.
        let hasOtherFiles = otherFiles(of: devotional).contains { !Self.isBlank($0.contents) }
        ContentUnavailableView {
            Label(hasOtherFiles ? "No Prose Yet" : "Nothing Written Yet", systemImage: "text.alignleft")
        } description: {
            if hasOtherFiles {
                Text("The work so far is in this writing’s other files.")
            } else {
                Text("This entry has no body text.")
            }
        } actions: {
            // Nothing written here yet, but something written beside it.
            // The same picker as the header's, so the reader chooses which
            // rather than being handed whichever happened to be first.
            if hasOtherFiles {
                previewFilesMenu(devotional)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 36)
    }

    private var readingMode: LampReadingMode { LampReadingMode(storedValue: readingModeRawValue) }

    private var readingWordsPerMinute: Int {
        switch readingMode {
        case .silent: silentWordsPerMinute
        case .aloud: aloudWordsPerMinute
        }
    }

    /// Author, date, series and length. Reading time belongs beside them: these
    /// are written to a length, and "how long is this" is part of choosing what
    /// to read next.
    private func detailMetadata(_ devotional: LampDevotional) -> some View {
        let statistics = rowSummaries.slot(for: devotional).entry?.statistics
        return WrappingRow(spacing: 12) {
            if let author = devotional.author, !author.isEmpty {
                Label(author, systemImage: "person")
            }
            if let date = devotional.date, !date.isEmpty {
                Label(formattedDate(date), systemImage: "calendar")
            }
            if let series = devotional.seriesName, !series.isEmpty {
                Label(series, systemImage: "square.stack")
            }
            if let statistics, statistics.wordCount > 0 {
                ReadingTimeMenu(statistics: statistics, showsIcon: true)
            }
        }
        .font(.callout)
        .foregroundStyle(Color.lampSecondaryText)
    }

    /// Stored dates are the portable `yyyy-MM-dd`; a reader wants their own
    /// locale's rendering of the day.
    private func formattedDate(_ storedValue: String) -> String {
        guard let date = LampCalendarDate.date(from: storedValue) else { return storedValue }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private var sortOrder: WritingSortOrder {
        WritingSortOrder(rawValue: sortOrderRawValue) ?? .titleAscending
    }

    private var groupBy: WritingGroupBy {
        WritingGroupBy(rawValue: groupByRawValue) ?? .none
    }

    private func writingListSections(
        from visibleDevotionals: [LampDevotional]
    ) -> [WritingListSection] {
        guard groupBy != .none else {
            return [WritingListSection(
                id: "all-writing",
                title: nil,
                devotionals: visibleDevotionals
            )]
        }
        let grouping = WritingListGrouping(by: groupBy, library: model.devotionals)
        return Dictionary(grouping: visibleDevotionals, by: grouping.group(of:))
            .map { group, devotionals in
                WritingListSection(id: group.id, title: group.title, devotionals: devotionals)
            }
            .sorted { lhs, rhs in
                let order = (lhs.title ?? "").localizedStandardCompare(rhs.title ?? "")
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }

    private func devotionalPrecedes(_ lhs: LampDevotional, _ rhs: LampDevotional) -> Bool {
        switch sortOrder {
        case .titleAscending:
            return titlePrecedes(lhs, rhs, ascending: true)
        case .titleDescending:
            return titlePrecedes(lhs, rhs, ascending: false)
        case .dateNewest:
            return textPrecedes(lhs.date, rhs.date, lhs: lhs, rhs: rhs, ascending: false)
        case .dateOldest:
            return textPrecedes(lhs.date, rhs.date, lhs: lhs, rhs: rhs, ascending: true)
        case .recentlyModified:
            let left = lhs.lastModified ?? .distantPast
            let right = rhs.lastModified ?? .distantPast
            return left == right ? titlePrecedes(lhs, rhs, ascending: true) : left > right
        case .recentlyCreated:
            let left = lhs.created ?? .distantPast
            let right = rhs.created ?? .distantPast
            return left == right ? titlePrecedes(lhs, rhs, ascending: true) : left > right
        }
    }

    private func titlePrecedes(
        _ lhs: LampDevotional,
        _ rhs: LampDevotional,
        ascending: Bool
    ) -> Bool {
        let comparison = lhs.title.localizedStandardCompare(rhs.title)
        guard comparison != .orderedSame else { return lhs.id < rhs.id }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }

    private func textPrecedes(
        _ lhsText: String?,
        _ rhsText: String?,
        lhs: LampDevotional,
        rhs: LampDevotional,
        ascending: Bool
    ) -> Bool {
        let left = lhsText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhsText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if left?.isEmpty != false { return right?.isEmpty == false ? false : titlePrecedes(lhs, rhs, ascending: true) }
        if right?.isEmpty != false { return true }
        let comparison = left!.localizedStandardCompare(right!)
        guard comparison != .orderedSame else { return titlePrecedes(lhs, rhs, ascending: true) }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }

    /// Every series a writing is in, each once whatever its case, by name,
    /// in order.
    private var devotionalSeries: [String] {
        LampWritingSeries.spellingsHeld(model.devotionals.map(\.seriesName)).values
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func collectionName(for devotional: LampDevotional) -> String {
        WritingListGrouping.collectionName(of: devotional)
    }

    @ViewBuilder
    private func paneEditor(_ request: DevotionalEditorRequest) -> some View {
        let editor = InPlaceWritingEditor(request: request, editing: $editing, openElsewhere: $openElsewhere)
        #if DEBUG
        if let paneProbe { paneProbe.editor(request) } else { editor }
        #else
        editor
        #endif
    }

    /// Publish a choice and its frame together. Waiting for onChange of
    /// selection can lose a change that List undoes within the same turn,
    /// leaving a discarded callback with no replacement.
    private func choose(_ chosen: String?) {
        guard opening.frame.stage != .ground, !LampExactID.same(selection, chosen) else { return }
        // What was chosen last is what opens: a request still held would
        // take the pane from it once the writings are read.
        if chosen != nil {
            if requestedWriting != nil { requestedWriting = nil }
            places.forgetNewWriting()
            places.left = nil
            returned = nil
        }
        openingWriting = chosen.map { WritingActivity([$0]) }
        selection = chosen
        if opening.frame.stage == .editor, let chosen, LampExactID.same(chosen, paneWritingID),
           filteredDevotionals.first(where: { LampExactID.same($0.id, chosen) })?.isEditable == true { return }
        blockedChoice = nil
        if chosen != nil {
            assistantAsked = nil
            editorFocus.resignFirstResponderInside()
            pendingDraft = nil
            #if DEBUG
            opening.choose(at: paneProbe?.choiceTime ?? .now)
            #else
            opening.choose(at: .now)
            #endif
        } else if pendingDraft == nil, opening.frame.stage != .editor {
            // Invalidate the pending choice. A deselection leaves the
            // mounted editor alone.
            opening.request()
        }
    }

    private func startDraft(_ request: DevotionalEditorRequest) {
        // Over a request still held, and over the writing Writing was left
        // with: a new one comes first.
        requestedWriting = nil
        places.forgetNewWriting()
        places.left = nil
        returned = nil
        editorFocus.resignFirstResponderInside()
        pendingDraft = request
        blockedChoice = nil
        assistantAsked = nil
        openingWriting = nil
        selection = nil
        opening.request()
    }

    /// Register from the view that actually drew this frame. A held key's
    /// timer only arms the observer. Only the observer advances the pane.
    private func observeCommit(of frame: WritingPaneOpening.Frame) {
        quietTimer?.invalidate()
        if quietTimer != nil { quietTimer = nil }
        if frame.stage == .editor {
            #if DEBUG
            if paneProbe == nil { return }
            #else
            return
            #endif
        }
        let now = ContinuousClock.now
        if let deadline = frame.earliestCommit, deadline > now {
            let wait = (deadline - now).components
            let timer = Timer(timeInterval: Double(wait.seconds) + Double(wait.attoseconds) / 1e18, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if opening.frame == frame { observeCommit(of: frame) }
                }
            }
            quietTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        onNextIdle { now in
            guard opening.frame == frame else { return }
            #if DEBUG
            paneProbe?.committed(frame.stage, { choose($0) })
            paneProbe?.commands?(frame, {
                step(forward: true, in: writingListSections(from: filteredDevotionals))
            }, { beginEditing(in: nil) }, listSelection, { layout.toggleList(saved: &showsWritingList) })
            #endif
            guard let next = opening.committed(frame, at: now) else { return }
            if frame.stage == .list { openingRows.finish() }
            if next == .list {
                // Mount List with its highlight already chosen, before
                // its first layout can write to the selection binding.
                dropGoneFilters()
                takeUpNewWriting()
                takeRequestedNewWriting()
                takeRequestedDevotional()
                comeBack()
                selectFirstIfNeeded()
            } else if next == .editor {
                editorStarted = now
                if let draft = pendingDraft {
                    pendingDraft = nil
                    // Left before its first save, the draft is what is gone
                    // back to, not the writing before it.
                    lastPaneWritingID = nil
                    openElsewhere = nil
                    editing = draft
                } else if let selection {
                    open(selection)
                }
                // Said by the editor, where one opens. One waited for is about
                // to: the writing's last editor is still saving it.
                let waits = blockedChoice != nil && openElsewhere == nil
                if editing == nil, !waits { layout.setAssistantOpen(false) }
            }
            #if DEBUG
            model.writings.summaries.testRecording?.paneStages.append(next)
            #endif
            #if DEBUG || LAMP_MEASURE
            LampMeasure.writingStage(next, selection: selection, pending: true)
            #endif
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// A module can go, and the last writing of a series or a category, while
    /// another section is shown.
    private func dropGoneFilters() {
        dropGoneCategory()
        tidyFilters {
            if let module = $0.module, !model.writingModuleIDs.contains(LampExactID(module)) { $0.module = nil }
            $0.keepSeries(from: devotionalSeries)
        }
    }

    private func dropGoneCategory() {
        if let category = LampWritingCategory.foldedKey(filters.category), !model.devotionals.isEmpty,
           !model.devotionals.contains(where: { LampWritingCategory.foldedKey($0.category) == category }) {
            tidyFilters { $0.category = nil }
        }
    }

    /// Goes back to a new writing whose first save was made as Writing was
    /// left: this section never learned its id. While that save runs, nothing
    /// else is opened in its place.
    private func takeUpNewWriting() {
        guard opening.frame.stage != .ground, let left = places.newWriting else { return }
        guard awaitsNewWriting, requestedWriting == nil, requestedNewWriting == nil, places.left == nil else {
            return places.forgetNewWriting()
        }
        let isListed = model.devotionals.contains {
            $0.isEditable && LampExactID($0.id) == left.writing.id && LampExactID($0.moduleID) == left.writing.module
        }
        guard isListed || !left.isSaving else { return }
        places.forgetNewWriting()
        if isListed {
            places.left = left.writing
            comeBack()
        }
    }

    /// A new writing is still being saved from when Writing was left, and
    /// nothing has been chosen since.
    private var awaitsNewWriting: Bool {
        places.newWriting != nil && selection == nil && editing == nil && pendingDraft == nil
    }

    /// Puts the chosen writing in the pane, as `WritingPaneChoice` says.
    private func open(_ chosen: String) {
        let key = LampExactID(chosen)
        // The row shown, as the pane finds it (`selectedDevotional`): an
        // installed copy of a writing of the same id is another row.
        let listed = returnedWriting ?? filteredDevotionals.first { LampExactID($0.id) == key }
            ?? model.devotionals.first { LampExactID($0.id) == key }
        let choice = WritingPaneChoice.of(
            chosen: chosen,
            isEditable: listed?.isEditable,
            isOpenHere: paneWritingID.map { LampExactID($0) == key } ?? false,
            isBarred: WritingChatTurns.isBarred(chosen),
            isOpenElsewhere: OpenWritingEditors.isOpen(chosen),
            isHeld: WritingChatTurns.isHeld(chosen)
        )
        blockedChoice = choice == .wait || choice == .readOpenElsewhere ? chosen : nil
        // The read view has no assistant, and the wish doesn't wait for an
        // editor to come in its place.
        if choice == .read || choice == .readOpenElsewhere { assistantAsked = nil }
        switch choice {
        case .nothing: showAskedAssistant()
        case .edit:
            openElsewhere = nil
            var request = DevotionalEditorRequest(opening: chosen, replacing: editing)
            request.opensAgentPane = assistantAsked == key
            assistantAsked = nil
            editing = request
        case .readOpenElsewhere:
            openElsewhere = chosen
            editing = nil
        case .read, .wait:
            openElsewhere = nil
            editing = nil
        }
    }

    /// The writing the pane's editor has open, by its id: a new one's from
    /// its first save, which the request never learns.
    private var paneWritingID: String? {
        guard let editing else { return nil }
        return editorChrome.writingID(for: editing)
    }

    /// The writing the editor has open, as listed: a draft not yet saved
    /// has none.
    private var openWriting: LampDevotional? {
        guard let id = paneWritingID else { return nil }
        return model.devotionals.first { $0.isEditable && LampExactID($0.id) == LampExactID(id) }
    }

    private func ends(in sections: [WritingListSection]) -> LampMenuContext.Ends {
        let neighbours = previewNeighbours(of: selection ?? paneWritingID, in: sections)
        return .init(previous: neighbours.previous != nil, next: neighbours.next != nil)
    }

    // A repeated shortcut can arrive before the menu redraws. Read
    // the live selection each time, even while its highlight settles.
    private func step(forward: Bool, in sections: [WritingListSection]) {
        let neighbours = previewNeighbours(of: selection ?? paneWritingID, in: sections)
        guard let id = forward ? neighbours.next : neighbours.previous,
              model.devotionals.contains(where: { LampExactID.same($0.id, id) }) else { return }
        choose(id)
    }

    /// What the read view's strip offered for the writer's own writing,
    /// which is never read here now: stepping, presenting, sharing,
    /// exporting and deleting. The deck's control is the editor's own.
    /// - Parameter sections: the list as `body` laid it out, not sorted
    ///   again for the menu.
    private func openWritingMenu(
        _ devotional: LampDevotional, in sections: [WritingListSection], covered: Bool
    ) -> some View {
        let neighbours = previewNeighbours(of: selection ?? paneWritingID, in: sections)
        return Menu("More", systemImage: "ellipsis.circle") {
            Button("Present", systemImage: "play.rectangle") { output.present(devotional) }
                .disabled(covered)
            Divider()
            Button("Previous Writing", systemImage: "chevron.left") { step(forward: false, in: sections) }
                .disabled(neighbours.previous == nil)
            Button("Next Writing", systemImage: "chevron.right") { step(forward: true, in: sections) }
                .disabled(neighbours.next == nil)
            Divider()
            Group {
                shareControl(devotional)
                exportAction(devotional)
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    askToDelete(devotional)
                }
            }
            .disabled(covered)
        }
        .lampMenu()
        .help("Present, step through, share, export or delete this writing")
    }

    /// Share as Markdown. An installed writing's text is what it is; the
    /// writer's own may be open in an editor, here or in another window,
    /// and is shared as stored once that editor has saved what it has
    /// (`LibraryModel.storedWriting`): a ShareLink takes its text before
    /// anything can be saved.
    @ViewBuilder
    private func shareControl(_ devotional: LampDevotional) -> some View {
        if devotional.isEditable {
            Button("Share as Markdown…", systemImage: "square.and.arrow.up") { output.share(devotional) }
        } else {
            ShareLink(
                item: devotional.content,
                subject: Text(devotional.title),
                message: Text(devotional.summary ?? devotional.title)
            ) {
                Label("Share as Markdown", systemImage: "square.and.arrow.up")
            }
        }
    }

    private var output: WritingOutput {
        WritingOutput(model: model, openWindow: openWindow) { [paneVisibility] in paneVisibility.shownWindow }
    }

    private func beginEditing(in moduleID: String?) {
        startDraft(DevotionalEditorRequest(moduleID: moduleID))
    }

    private func presentationDecks(for devotional: LampDevotional) -> [LampPresentationDeck] {
        presentationDecksByDevotionalID[devotional.id] ?? []
    }

    @MainActor
    private func monitorLinkedPresentationDecks() async {
        while !Task.isCancelled {
            let rootURL = model.library.rootURL
            let decks = try? await Task.detached(priority: .utility) {
                try LinkedPresentationDeckLookup.groupedByDevotional(rootURL: rootURL)
            }.value
            if let decks, decks != presentationDecksByDevotionalID {
                presentationDecksByDevotionalID = decks
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private var devotionalCategories: [String] {
        LampWritingCategory.kindsHeld(model.devotionals.map(\.category))
    }

    /// The categories held, and how many writings are in each, from one walk
    /// of the list.
    /// Keyed by the folded key, which is nil for a writing in no category —
    /// an `Optional` key rather than a sentinel, so a chip and a row agree by
    /// construction.
    private var devotionalCategoryCounts: (order: [String], byCategory: [String?: Int]) {
        var byCategory: [String?: Int] = [:]
        for devotional in model.devotionals {
            byCategory[LampWritingCategory.foldedKey(devotional.category), default: 0] += 1
        }
        return (LampWritingCategory.kindsHeld(model.devotionals.map(\.category)), byCategory)
    }

    private var devotionalCollections: [(id: String, name: String)] {
        var names = Dictionary(grouping: model.devotionals, by: \.moduleID)
            .mapValues { $0.first.map(collectionName) ?? "" }
        // Keep the selection visible and clearable after its last row goes.
        if let moduleFilter = filters.module, names[moduleFilter] == nil {
            names[moduleFilter] = model.writingModuleName(moduleFilter)
        }
        return names.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder private func exportAction(_ devotional: LampDevotional) -> some View {
        if WritingOutput.canExport(module: devotional.moduleID) {
            Button("Export…", systemImage: "square.and.arrow.up") { output.export(devotional) }
        } else {
            Button("Export unavailable — export the whole module in Modules", systemImage: "square.and.arrow.up") {}
                .disabled(true)
        }
    }

    /// What deleting will take, including the decks that go with the writing.
    ///
    /// Named, with their slide counts, because a deck can be a great deal of
    /// work — one of this library's is 74 slides — and a writing's decks now
    /// go when it does. A confirmation that does not say so is an ambush.
    private var deletionWarning: String {
        Self.deletionWarning(
            decks: pendingDeletion.writing.flatMap { presentationDecksByDevotionalID[$0.id] } ?? [],
            files: pendingDeletion.files)
    }

    /// The writing the question on screen is about, and its files.
    struct PendingDeletion {
        private(set) var writing: LampDevotional?
        private(set) var files = WritingFilesToDelete()

        /// Another asked about meanwhile doesn't take its place: the person
        /// would confirm one question and delete the writing of another.
        mutating func ask(about writing: LampDevotional, files: WritingFilesToDelete) {
            guard self.writing == nil else { return }
            (self.writing, self.files) = (writing, files)
        }
    }

    /// What will become of the files a deleted writing leaves.
    struct WritingFilesToDelete {
        /// Whether this Mac will move them to the Trash. Of the server's
        /// copies nothing is said but where there is no other.
        var clearsUp = false
        /// Sources with no copy here, or nil where that couldn't be read.
        /// Where this Mac clears up, one that was asked back isn't among them:
        /// nothing is moved before it is here.
        var sourcesAway: Int? = 0
    }

    /// Asked first, since the question can't change once it is on screen.
    private func askToDelete(_ devotional: LampDevotional) {
        let root = model.library.rootURL
        let clearsUp = model.installController?.movesDeletedWritingsToTheTrash == true
            && LampSyncIdentityTrust.trustsIdentity(ofVolumeAt: root)
        Task {
            let away = await LampWorkspaceSources.countOnlyOnTheServer(
                ofWriting: devotional.id, askedBackToo: !clearsUp, inLibraryAt: root)
            pendingDeletion.ask(about: devotional, files: .init(clearsUp: clearsUp, sourcesAway: away))
        }
    }

    static func deletionWarning(decks: [LampPresentationDeck], files: WritingFilesToDelete) -> String {
        // Not "from this Mac": deleting records a tombstone, which is how
        // the deletion reaches the other devices rather than the writing
        // coming back on the next sync.
        let writing = "This deletes the writing from your library — from this Mac, and from your "
            + "other devices the next time they sync. Installed module entries are never modified.\n\n"
            + fate(of: files)
        guard !decks.isEmpty else { return writing }
        let named = decks
            .map { "\u{201C}\($0.title)\u{201D} (\($0.slides.count) slides)" }
            .joined(separator: ", ")
        let lead = decks.count == 1
            ? "Its deck goes with it"
            : "Its \(decks.count) decks go with it"
        return "\(writing)\n\n\(lead): \(named)."
    }

    private static func fate(of files: WritingFilesToDelete) -> String {
        let own = "Its sources, chats and saved versions stay", count = files.sourcesAway
        if files.clearsUp {
            let away = switch count {
            case nil: " Some of its sources may be only on the server. Those stay there."
            case 0?: ""
            case 1?: " 1 of its sources is only on the server. That stays there."
            case let count?: " \(count) of its sources are only on the server. Those stay there."
            }
            return "\(own) for 30 days. Then this Mac moves them to the Trash.\(away)"
        }
        return switch count {
        case nil: "\(own) on this Mac. Some of its sources may be only on the server. Those stay there."
        case 0?: "\(own) on this Mac."
        case 1?: "\(own) on this Mac, but for 1 source that is only on the server. That stays there."
        case let count?: "\(own) on this Mac, but for \(count) sources that are only on the server. Those stay there."
        }
    }

    private func delete(_ devotional: LampDevotional) {
        pendingDeletion = .init()
        Task {
            do {
                try await model.deletePersonalDevotional(id: devotional.id, moduleID: devotional.moduleID)
                // The first writing the filter shows, and only if the one
                // selected went: the first of the whole library can be one
                // the filter hides, and an editor open on another writing
                // stays. An editor open on the deleted writing was closed
                // before it was deleted (`deletePersonalDevotional`).
                selectFirstIfNeeded()
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    /// Fills in a selection whenever the current one is not in the visible list.
    ///
    /// This deliberately does *not* try to preserve a deselection the reader made:
    /// `List` also writes nil into the binding while it is laying out, and the two
    /// are indistinguishable from here. Treating nil as intentional left the view
    /// opening with nothing selected at all. Clicking away still empties the
    /// preview — nothing calls this until the data or a filter actually changes.
    private func selectFirstIfNeeded() {
        // Not while an editor is open: a save that takes the writing out of the
        // filter would otherwise move the editor to another, or to a draft.
        // Nor while a request is held, whose writing is the one to open, or a
        // new writing's first save or a search is waited for, nor over the
        // writing come back to.
        guard opening.frame.stage != .ground, editing == nil, pendingDraft == nil, requestedWriting == nil,
              places.left == nil, returnedWriting == nil, !awaitsNewWriting, !awaitsSearch else { return }
        if !filteredDevotionals.contains(where: { LampExactID.same($0.id, selection) }) {
            choose(filteredDevotionals.first?.id)
        }
    }
}

struct DevotionalPresentationView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("devotional.fontSize") private var devotionalFontSize = 17.0
    let request: DevotionalPresentationRequest

    private var devotional: LampDevotional? {
        model.devotionals.first { $0.id == request.devotionalID }
    }

    var body: some View {
        Group {
            if let devotional {
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(devotional.title).font(.title.bold())
                            if let subtitle = devotional.subtitle {
                                Text(subtitle).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Close Presenter", systemImage: "xmark") {
                            dismissWindow(id: "devotional-presenter")
                        }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.lampSecondary)
                        .help("Close presenter")
                    }
                    .padding(24)
                    Divider()
                    ScrollView {
                        let numbered = LampDevotionalFootnotes.numbered(
                            content: devotional.displayMarkdown,
                            footnotes: devotional.footnotes
                        )
                        VStack(alignment: .leading, spacing: 24) {
                            DevotionalContentView(
                                markdown: LampDevotionalFootnotes.displayContent(numbered),
                                libraryRootURL: model.library.rootURL,
                                devotionalID: devotional.id,
                                mediaReferences: devotional.mediaReferences,
                                fontSize: devotionalFontSize + 5
                            )
                            if !numbered.footnotes.isEmpty {
                                Divider()
                                DevotionalFootnoteList(
                                    footnotes: numbered.footnotes,
                                    fontSize: devotionalFontSize + 2,
                                    lineSpacing: 6,
                                    typeface: .serif
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: 920, alignment: .leading)
                        .padding(48)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Writing Unavailable",
                    systemImage: "doc.questionmark",
                    description: Text("This writing is no longer in the library.")
                )
            }
        }
        .frame(minWidth: 1_020, minHeight: 720)
        .background(DevotionalFullScreenWindowController())
    }
}

private struct DevotionalFullScreenWindowController: NSViewRepresentable {
    func makeNSView(context: Context) -> DevotionalFullScreenTriggerView {
        DevotionalFullScreenTriggerView()
    }

    func updateNSView(_ view: DevotionalFullScreenTriggerView, context: Context) {}
}

private final class DevotionalFullScreenTriggerView: NSView {
    private var didEnterFullScreen = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didEnterFullScreen else { return }
        didEnterFullScreen = true
        DispatchQueue.main.async {
            window.collectionBehavior.insert(.fullScreenPrimary)
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }
    }
}

struct QuizzesView: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.isPlaceShown) private var isPlaceShown
    @AppStorage("quiz.defaultAgeGroup") private var defaultQuizAgeGroup = ""
    @AppStorage("quiz.alwaysShowAnswers") private var alwaysShowAnswers = false
    @State private var selectedModuleID: String?
    @State private var selectedAgeGroupID: String?
    @State private var day = LampPlanCalendar.dayNumber(for: Date())
    @State private var questions: [LampQuizQuestion] = []
    @State private var revealedAnswers: Set<Int64> = []
    @State private var isLoading = false
    /// What `questions` were read for (`loadKey`).
    @State private var loadedKey: String?
    @StateObject private var readAloud = QuizReadAloudController()

    /// The quiz module a search result asked for, taken once.
    @Binding var initialModuleID: String?
    let showImporter: () -> Void
    let openReference: (Int) -> Void

    /// Opens the quiz module a search result named, and forgets the request.
    private func takeRequestedModule() {
        guard let id = initialModuleID else { return }
        selectedModuleID = id
        initialModuleID = nil
    }

    private var selectedModule: LampQuizModule? {
        model.quizModules.first { $0.id == selectedModuleID } ?? model.quizModules.first
    }

    private var selectedPlan: LampReadingPlan? {
        guard let planID = selectedModule?.planID else { return nil }
        return model.plans.first { $0.id == planID }
    }

    private var maximumDay: Int {
        max(selectedPlan?.duration ?? 366, 1)
    }

    private var loadKey: String {
        "\(selectedModule?.id ?? "none"):\(selectedAgeGroupID ?? "none"):\(day)"
    }

    private var currentYear: Int {
        LampPlanCalendar.year(for: Date())
    }

    private var selectedDateDescription: String {
        LampPlanCalendar.date(forDayNumber: day, year: currentYear)?
            .formatted(date: .long, time: .omitted)
            ?? "Day \(day)"
    }

    var body: some View {
        Group {
            if model.quizModuleInstallations.isEmpty {
                LampEmptyState(
                    systemImage: LampLibraryPlace.quizzes.systemImage,
                    caption: "Quizzes",
                    title: "No Quizzes Yet",
                    message: "Questions on each day’s reading, set for every age group. A quiz comes as a .lamp file: add one to begin."
                ) {
                    Button("Add Quiz…", systemImage: "plus", action: showImporter)
                        .buttonStyle(.lampProminent)
                }
            } else if let quiz = selectedModule {
                VStack(spacing: 0) {
                    quizControls(quiz)
                    Divider()
                    questionContent(quiz)
                }
            } else {
                ProgressView("Loading Quizzes…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .placeChrome { $0.navigationTitle("Quizzes") }
        .onPlaceShown {
            // Back to today, whatever day it was left on.
            day = LampPlanCalendar.dayNumber(for: Date())
            takeRequestedModule()
            // The age group preferred now, where it was chosen elsewhere.
            if selectedAgeGroupID != defaultQuizAgeGroup { selectedAgeGroupID = nil }
            configureSelection()
        }
        .onChange(of: initialModuleID) { _, _ in takeRequestedModule() }
        // Out of view, it is put right on the way back, and what it falls
        // back to there isn't the reader's choice of age group.
        .onChange(of: model.quizModules) { _, _ in if isPlaceShown { configureSelection() } }
        .onChange(of: selectedModuleID) { _, _ in configureAgeGroup() }
        .onChange(of: loadKey) { _, _ in readAloud.stop() }
        .onChange(of: alwaysShowAnswers) { _, _ in readAloud.stop() }
        .onChange(of: selectedAgeGroupID) { _, ageGroupID in
            if let ageGroupID, isPlaceShown { defaultQuizAgeGroup = ageGroupID }
        }
        .placeTask(id: loadKey) { await loadQuestions() }
        .onPlaceHidden { readAloud.stop() }
    }

    /// What the age-group menu says it is set to. The pop-up it replaced drew
    /// this itself from the chosen tag.
    private func selectedAgeGroupLabel(in quiz: LampQuizModule) -> String {
        guard let ageGroup = quiz.ageGroups.first(where: { $0.id == selectedAgeGroupID }) else {
            return "Age Group"
        }
        return "\(ageGroup.label) (\(ageGroup.ageRange))"
    }

    /// The quiz, the age group and the day, on one line over the column of
    /// questions and aligned to it. Spread across the full window, the
    /// controls floated with gaps of their own choosing and lined up with
    /// nothing below them.
    private func quizControls(_ quiz: LampQuizModule) -> some View {
        HStack(alignment: .center, spacing: 12) {
            // A menu holding the choice, rather than a pop-up `Picker`: a
            // pop-up is an AppKit control that no button style reaches, so
            // these two were the system's rounded squares standing beside
            // Lamp's own capsules. The label carries what is chosen, which is
            // what the pop-up showed.
            Menu {
                Picker("Quiz", selection: $selectedModuleID) {
                    ForEach(model.quizModules) { module in
                        Text(module.name).tag(Optional(module.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(quiz.name)
            }
            .lampMenu()
            // Compact, like the day stepper on the other side of this row.
            .controlSize(.small)
            .fixedSize()
            .help("Quiz")

            Menu {
                Picker("Age Group", selection: $selectedAgeGroupID) {
                    ForEach(quiz.ageGroups) { ageGroup in
                        Text("\(ageGroup.label) (\(ageGroup.ageRange))")
                            .tag(Optional(ageGroup.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(selectedAgeGroupLabel(in: quiz))
            }
            .lampMenu()
            .controlSize(.small)
            .fixedSize()
            .help("Age group")

            Spacer(minLength: 12)

            // The day, stepped either way. The date it falls on heads the
            // questions just below, in full.
            HStack(spacing: 2) {
                Button("Previous Day", systemImage: "chevron.left") {
                    day = max(day - 1, 1)
                }
                .disabled(day <= 1)
                Text("Day \(day)")
                    .font(.callout.weight(.medium).monospacedDigit())
                    .frame(minWidth: 64)
                    .help(selectedDateDescription)
                Button("Next Day", systemImage: "chevron.right") {
                    day = min(day + 1, maximumDay)
                }
                .disabled(day >= maximumDay)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Day")

            QuizOptionsMenu()
                .controlSize(.small)
        }
        .frame(maxWidth: QuizzesView.columnWidth)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    /// The column the questions are read in: answers run to two lines at
    /// most, rather than one line of a hundred characters.
    static let columnWidth: CGFloat = 740

    @ViewBuilder
    private func questionContent(_ quiz: LampQuizModule) -> some View {
        if isLoading {
            ProgressView("Loading \(selectedDateDescription)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if questions.isEmpty {
            ContentUnavailableView(
                "No Questions for \(selectedDateDescription)",
                systemImage: LampLibraryPlace.quizzes.systemImage,
                description: Text("Day \(day) · Choose another date or age group.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(selectedDateDescription)
                                .font(.largeTitle.bold())
                            Text(quiz.name)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(questions.count) question\(questions.count == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)

                    ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                        questionCard(question, number: index + 1)
                    }
                }
                .frame(maxWidth: Self.columnWidth)
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            // No ground of its own: the window's own, as every other page
            // shows, with the cards a step off it. It used to paint
            // `windowBackgroundColor` for "the window", which is a few
            // percent darker than the window actually is, so this was the one
            // page in the app that did not match the ground around it.
        }
    }

    private func questionCard(_ question: LampQuizQuestion, number: Int) -> some View {
        QuizQuestionCard(
            question: question,
            number: number,
            answerVisible: alwaysShowAnswers || revealedAnswers.contains(question.id),
            allowsAnswerToggle: !alwaysShowAnswers,
            showsTheme: true,
            readAloud: readAloud,
            openReference: openReference,
            toggleAnswer: {
                readAloud.stop()
                if revealedAnswers.contains(question.id) {
                    revealedAnswers.remove(question.id)
                } else {
                    revealedAnswers.insert(question.id)
                }
            }
        )
    }

    private func configureSelection() {
        if !model.quizModules.contains(where: { $0.id == selectedModuleID }) {
            selectedModuleID = model.quizModules.first?.id
        }
        configureAgeGroup()
    }

    private func configureAgeGroup() {
        guard let quiz = selectedModule else {
            selectedAgeGroupID = nil
            return
        }
        if !quiz.ageGroups.contains(where: { $0.id == selectedAgeGroupID }) {
            selectedAgeGroupID = quiz.ageGroups.first { $0.id == defaultQuizAgeGroup }?.id
                ?? quiz.ageGroups.first?.id
        }
        day = min(max(day, 1), maximumDay)
    }

    private func loadQuestions() async {
        guard let quiz = selectedModule,
              let ageGroupID = selectedAgeGroupID else {
            questions = []
            loadedKey = nil
            return
        }
        // Back in view on the same day's questions, they stay as they were
        // while they are read again.
        let key = loadKey
        if key != loadedKey {
            isLoading = true
            revealedAnswers = []
        }
        let loaded = await model.quizQuestions(
            moduleID: quiz.id,
            day: day,
            ageGroup: ageGroupID
        )
        guard !Task.isCancelled else { return }
        questions = loaded
        loadedKey = key
        isLoading = false
    }
}

/// Quiz text uses the same appearance vocabulary as scripture and commentary,
/// while retaining its own preference values for the narrower quiz layout.
struct QuizOptionsMenu: View {
    @AppStorage("quiz.fontSize") private var fontSize = LampTextScale.quizText.defaultValue
    @AppStorage("quiz.lineSpacing") private var lineSpacing = LampTextScale.quizLineSpacing.defaultValue
    @AppStorage("quiz.typeface") private var typeface = ProseTypeface.quizDefault
    @AppStorage("quiz.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    @AppStorage("quiz.alwaysShowAnswers") private var alwaysShowAnswers = false

    var body: some View {
        Menu("Quiz Options", systemImage: "textformat") {
            Toggle("Show Answers by Default", isOn: $alwaysShowAnswers)

            Divider()

            TextSizeMenuItems(
                text: ProseTextSettings(
                    fontSize: $fontSize, lineSpacing: $lineSpacing, typeface: $typeface, defaultTypeface: .quizDefault,
                    fontScale: .quizText, lineSpacingScale: .quizLineSpacing
                ),
                previewContextAmount: $previewContextAmount
            )
        }
        // A capsule like the two beside it, not a borderless label: all three
        // stand in the same row over the questions.
        .lampMenu()
        .fixedSize()
        .help("Choose quiz answers, preview context, typeface, text size, and line spacing")
    }
}

struct QuizQuestionCard: View {
    @AppStorage("quiz.fontSize") private var fontSize = LampTextScale.quizText.defaultValue
    @AppStorage("quiz.lineSpacing") private var lineSpacing = LampTextScale.quizLineSpacing.defaultValue
    @AppStorage("quiz.typeface") private var typeface = ProseTypeface.quizDefault
    @AppStorage("quiz.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    @AppStorage("reader.readAloud.voice") private var readAloudVoice = ""
    @AppStorage("reader.readAloud.rate") private var readAloudRate = 0.5
    let question: LampQuizQuestion
    /// Its place in the day's quiz, shown at the head of the card. Nil
    /// where a single question stands alone.
    var number: Int? = nil
    let answerVisible: Bool
    let allowsAnswerToggle: Bool
    let showsTheme: Bool
    @ObservedObject var readAloud: QuizReadAloudController
    let openReference: (Int) -> Void
    let toggleAnswer: () -> Void
    @State private var linkActivationGate = ReaderLinkActivationGate()
    @State private var previewLink: LampScriptureLink?
    /// Where the pointer is inside this card, and how big the card is, so a
    /// preview can be put beside the reference it is about.
    @State private var pointerInCard: CGPoint?
    @State private var cardSize: CGSize = .zero
    /// Held still while a preview is open, so moving the mouse afterwards
    /// does not drag the popover around.
    @State private var previewAnchor: UnitPoint = .center

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                // Numbered, so fifteen like cards read as a sequence, and a
                // child can be asked "number four" across the room.
                if let number {
                    Text("\(number)")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.75))
                        .frame(minWidth: 26, minHeight: 26)
                        .background(Color.primary.opacity(0.07), in: Circle())
                        .accessibilityLabel("Question \(number)")
                }
                Button {
                    openReference(question.startReference)
                } label: {
                    Label(question.readingDescription, systemImage: "book")
                }
                .buttonStyle(.plain)
                // A verse reference that takes you somewhere, so it is a
                // link. ColorRules.md keeps the accent for controls and for
                // what is selected, never for links inside text — and it is
                // the same blue as the references inside the question below.
                .foregroundStyle(Color.lampLink)

                Spacer()

                if question.isChristFocused {
                    Label("Christ-focused", systemImage: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(.iconOnly)
                        .help("Christ-focused question")
                }
                if showsTheme, !question.theme.isEmpty {
                    Text(question.theme.capitalized)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.82))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                }

                Button(action: toggleReadAloud) {
                    Label(readAloudButtonTitle, systemImage: readAloudButtonImage)
                        .font(.system(size: 14))
                        .foregroundStyle(.primary.opacity(0.75))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(readAloudButtonTitle)
            }

            quizText(question.question, annotations: question.questionAnnotations, weight: .semibold)

            if answerVisible {
                // The answer on a ground of its own, so an answered card is
                // told from an unanswered one by more than its height.
                VStack(alignment: .leading, spacing: 10) {
                quizText(question.answer, annotations: question.answerAnnotations, weight: .regular)

                let references = Array(Set(question.references + question.crossReferences)).sorted()
                if !references.isEmpty {
                    ScrollView(.horizontal) {
                        // Spaced as separate targets, not a run of blue.
                        HStack(spacing: 16) {
                            ForEach(references, id: \.self) { reference in
                                ScriptureReferenceButton(link: LampScriptureLink(
                                    startReference: reference
                                ), contextAmount: previewContextAmount)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(QuizCardSurface.answer, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if allowsAnswerToggle {
                // Neutral, in the text's own colour: a red pill on every card
                // read as a warning beside the blue references, two accents
                // competing; the weight of the label carries it instead.
                Button(action: toggleAnswer) {
                    Label(
                        answerVisible ? "Hide Answer" : "Reveal Answer",
                        systemImage: answerVisible ? "eye.slash" : "eye"
                    )
                    .fontWeight(answerVisible ? .regular : .medium)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.lampSecondary)
            }
        }
        .padding(showsTheme ? 20 : 13)
        .background(
            showsTheme ? AnyShapeStyle(QuizCardSurface.card) : AnyShapeStyle(.background.secondary),
            in: RoundedRectangle(cornerRadius: showsTheme ? LampMetrics.cardRadius : 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: showsTheme ? LampMetrics.cardRadius : 10, style: .continuous)
                .strokeBorder(showsTheme ? AnyShapeStyle(Color.lampCardStroke) : AnyShapeStyle(.separator.opacity(0.45)))
                .allowsHitTesting(false)
        }
        .overlay {
            ReaderNativeContextMenuAugmenter(entries: [], openLink: activateLink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.openURL, OpenURLAction { url in
            activateLink(url)
            return .handled
        })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
        .onContinuousHover { phase in
            if case .active(let point) = phase { pointerInCard = point }
        }
        // Beside the reference, not in the middle of the card. The card can
        // be the height of several questions, so a popover anchored to its
        // bounds came up nowhere near the words that were clicked.
        .popover(item: $previewLink, attachmentAnchor: .point(previewAnchor)) { link in
            ScriptureReferencePopover(
                link: link,
                contextAmount: previewContextAmount
            )
        }
    }

    private func quizText(
        _ content: String,
        annotations: [LampVerseAnnotation],
        weight: Font.Weight
    ) -> some View {
        // Annotations count code points (QuizAnnotatedText).
        Text(QuizAnnotatedText.attributed(content, annotations: annotations))
            // The scripture it quotes opens the passage, so it reads as a link
            // rather than taking the app's accent.
            .tint(.lampLink)
            .font(.system(
                size: LampTextScale.quizText.clamped(fontSize),
                weight: weight,
                design: typeface.design
            ))
            .lineSpacing(LampTextScale.quizLineSpacing.clamped(lineSpacing))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where the pointer last was, as a fraction of the card.
    ///
    /// SwiftUI cannot anchor a popover to a range inside a `Text`, so there is
    /// no handle on the reference itself. The click is the next best thing and
    /// in practice the same place: the reader clicked the link, so that is
    /// where it is.
    private var pointerUnitPoint: UnitPoint {
        guard let pointerInCard, cardSize.width > 1, cardSize.height > 1 else {
            return .center
        }
        return UnitPoint(
            x: min(max(pointerInCard.x / cardSize.width, 0), 1),
            y: min(max(pointerInCard.y / cardSize.height, 0), 1)
        )
    }

    private func activateLink(_ url: URL) {
        guard linkActivationGate.shouldActivate(url, at: ProcessInfo.processInfo.systemUptime),
              let link = ScriptureAnnotationLink(url: url) else { return }
        previewAnchor = pointerUnitPoint
        previewLink = LampScriptureLink(
            startReference: link.startReference,
            endReference: link.endReference
        )
    }

    private func toggleReadAloud() {
        readAloud.toggle(
            questionID: question.id,
            text: spokenText,
            voiceIdentifier: readAloudVoice,
            rate: readAloudRate
        )
    }

    private var spokenText: String {
        var text = "Question. \(question.question)"
        if answerVisible { text += " Answer. \(question.answer)" }
        return text
    }

    private var isCurrentSpeech: Bool {
        readAloud.currentQuestionID == question.id
    }

    private var readAloudButtonTitle: String {
        guard isCurrentSpeech else { return "Read Question Aloud" }
        switch readAloud.state {
        case .stopped: return "Read Question Aloud"
        case .playing: return "Pause Reading"
        case .paused: return "Resume Reading"
        }
    }

    private var readAloudButtonImage: String {
        guard isCurrentSpeech else { return "speaker.wave.2" }
        switch readAloud.state {
        case .stopped: return "speaker.wave.2"
        case .playing: return "pause.fill"
        case .paused: return "play.fill"
        }
    }
}

/// The quiz page's layers: the window's own ground, which the page paints
/// nothing to show, cards one step off it, and the revealed answer set into
/// its card.
enum QuizCardSurface {
    static var card: Color { .lampCardFill }
    static var answer: Color { Color.primary.opacity(0.05) }
}

/// What another app asked Lamp to start, said where the writing turns up: as
/// with a plan, the asking happened elsewhere, and this is the only place the
/// reader learns their library has a writing in it they did not start here.
struct StartedWritingNotice: View {
    @EnvironmentObject private var model: LibraryModel

    var body: some View {
        if let message = model.startedWritingMessage {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(message, systemImage: "square.and.pencil")
                    .wrapsAsANotice()
                Spacer(minLength: 0)
                Button("Dismiss", systemImage: "xmark") { model.startedWritingMessage = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Writing's list beside the pane, as Books lays out its own: a list of a
/// width the reader set, kept, beside the page. In an HSplitView the list
/// shrank when a click on its empty space cleared the selection and the page
/// beside it changed.
///
/// Its own view, holding the width it is given: a window being resized
/// changes it at every step, and the section that makes the list filters
/// and groups the whole library each time it is drawn. Only whether the list
/// fits beside an editor is handed back, as it changes (`WritingPaneRoom`).
///
/// One list, drawn over the pane's leading edge: beside an editor that has
/// room, the pane is moved over by its width; where there is none and the
/// list is asked back, it floats over the editor instead, which asks for no
/// width, so the window is never made to grow. Hidden, it slides away and
/// takes no clicks.
private struct WritingColumns<ListContent: View, Pane: View>: View {
    @Binding var preferredListWidth: Double
    let showsList: Bool
    let isEditing: Bool
    let listFloats: Bool
    let roomChanged: (Bool) -> Void
    @ViewBuilder let list: ListContent
    @ViewBuilder let pane: Pane

    @State private var width = 0.0
    @State private var fits: Bool?

    private static var narrowestListWidth: Double { 240 }
    private static var widestListWidth: Double { 420 }

    var body: some View {
        let listWidth = shownListWidth
        let inline = showsList && !listFloats
        HStack(spacing: 0) {
            // The list's room, by width, so the page beside it moves rather
            // than jumping: see `LampPaneWidth`. The only width the list
            // takes in layout: drawn in an overlay, a hidden or floating
            // list never holds the pane wider than it is offered.
            Color.clear.lampPaneWidth(inline ? listWidth + 1 : 0)
            pane
        }
        .overlay(alignment: .leading) {
            // The list and its divider. The divider is the one point.
            HStack(spacing: 0) {
                list
                    .frame(width: listWidth)
                    // A side pane, so it recedes one step from the writing
                    // beside it, as the details pane on the other side does.
                    .background(Color.lampPaneGround)
                LampColumnResizeHandle(
                    preferredWidth: widthAsDragged,
                    displayedWidth: listWidth,
                    minimumWidth: Self.narrowestListWidth,
                    maximumWidth: Self.widestListWidth,
                    label: "Resize Writing List"
                )
            }
            .shadow(color: .black.opacity(showsList && listFloats ? 0.18 : 0), radius: 8)
            .offset(x: showsList ? 0 : -(listWidth + 9))
            .allowsHitTesting(showsList)
            .accessibilityHidden(!showsList)
        }
        .clipped()
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { measured in
            width = measured
            let now = WritingPaneRoom.fitsList(paneWidth: measured, listWidth: Self.narrowestListWidth)
            guard now != fits else { return }
            fits = now
            roomChanged(now)
        }
    }

    private var preferredWidth: Double {
        min(max(preferredListWidth, Self.narrowestListWidth), Self.widestListWidth)
    }

    /// The widest the list may be drawn beside an editor: what leaves the
    /// editor its comfortable width, or, floating over it, what leaves some
    /// of it in view. Nil with no editor.
    private var listRoom: Double? {
        guard isEditing, width > 0 else { return nil }
        return listFloats ? width - 120 : width - 1 - WritingPaneRoom.comfortableEditorWidth
    }

    /// The list's width as drawn: the reader's, but beside an editor no
    /// wider than its room, down to the list's narrowest. So the list gives
    /// way first, and folds only when even its narrowest leaves no room.
    private var shownListWidth: Double {
        guard let listRoom else { return preferredWidth }
        return max(Self.narrowestListWidth, min(preferredWidth, listRoom))
    }

    /// The reader's width for the list, as the resize handle sets it: beside
    /// an editor it widens only as far as the list can be drawn, and a step
    /// that cannot move the divider is not kept, so the width the editor's
    /// room holds back is not written over the one the reader chose. Found
    /// by a Codex review.
    private var widthAsDragged: Binding<Double> {
        Binding(
            get: { preferredListWidth },
            set: { asked in
                let shown = shownListWidth
                if asked < shown {
                    preferredListWidth = asked
                    return
                }
                let reachable = min(asked, listRoom ?? .infinity)
                guard reachable > shown else { return }
                preferredListWidth = reachable
            }
        )
    }
}

/// The writing editor in Writing's pane, beside the list. It has no Done:
/// the writer's own writing is always edited here. What it is handed
/// (`WritingEditorDone`) is for an editor turned away because another
/// window has the writing, and for a writing gone.
///
/// Its own view, because this section watches the library and is drawn
/// again with every save of the writing being edited. Made there, the
/// closures it hands the editor were new each time, which the editor read,
/// so each autosave drew the whole editor again. Made here, they are made
/// again only when the writing being edited changes.
private struct InPlaceWritingEditor: View {
    let request: DevotionalEditorRequest
    @Binding var editing: DevotionalEditorRequest?
    @Binding var openElsewhere: String?

    var body: some View {
        WritingEditor(request: request)
            // For an editor turned away because another has the writing,
            // which goes at once, and for a writing gone. The toolbar has
            // no Done here (`WritingEditorToolbar`).
            .environment(\.writingEditorDone, done)
    }

    private var done: WritingEditorDone {
        let shown = request.editorIdentity
        // Called only for an editor turned away because another window
        // has the writing: the pane shows it read, with the way there.
        var done = WritingEditorDone(help: "Show the writing") {
            guard editing?.editorIdentity == shown else { return }
            openElsewhere = request.devotionalID
            editing = nil
        }
        // The writing deleted while open: the pane moves on, if it still
        // shows that editor. Made here, from a binding: a closure handed down
        // by the section would be a new one at every save, and draw the
        // editor again with it.
        done.gone = {
            guard editing?.editorIdentity == shown else { return }
            editing = nil
        }
        return done
    }
}
