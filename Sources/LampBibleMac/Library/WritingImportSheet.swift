import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Markdown files that have been read and planned, waiting for the person to
/// choose which become writing.
struct PendingWritingImport: Identifiable {
    let id = UUID()
    let sourceName: String
    let plan: LampWritingImportPlan
    /// Set when an agent asked for this import (`import_writings`), so what
    /// the person decides can be left for it to read.
    var requestID: String?
    /// What the agent wanted the person to know.
    var note: String?
}

/// Brings the Import window forward when an agent's import is waiting for
/// review, since its sheet is shown there. Put on each reader window.
struct WritingImportReviewOpener: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onChange(of: model.pendingWritingImport?.requestID, initial: true) { _, requestID in
                if requestID != nil { openWindow(id: "add-to-library") }
            }
            // Its result too, which is shown there: the window closed while
            // the import ran would otherwise hold it, and the next agent
            // import behind it, unseen.
            .onChange(of: model.writingImportReceipt?.id, initial: true) { _, receipt in
                if receipt != nil { openWindow(id: "add-to-library") }
            }
    }
}

/// What importing a folder or files of writing would do, file by file, with
/// nothing written until Import. New and updated writings come ticked; one
/// changed in Lamp since its file was saved waits to be chosen, and one that
/// cannot be imported says why.
struct WritingImportSheet: View {
    let pending: PendingWritingImport
    let onImport: (Set<String>) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String>
    @State private var onlyWithNotes = false

    init(
        pending: PendingWritingImport,
        onImport: @escaping (Set<String>) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.pending = pending
        self.onImport = onImport
        self.onCancel = onCancel
        _selection = State(initialValue: Set(
            pending.plan.items.filter(\.importsByDefault).map(\.id)
        ))
    }

    private var items: [LampWritingImportItem] { pending.plan.items }

    private var shownItems: [LampWritingImportItem] {
        onlyWithNotes ? items.filter(Self.hasNotes) : items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import Writing from \(pending.sourceName)")
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(pending.plan.reviewSummary)
                    .foregroundStyle(.secondary)
                if pending.requestID != nil {
                    Label(
                        pending.note.map { "Asked for by an agent: \($0)" }
                            ?? "Asked for by an agent.",
                        systemImage: "sparkles"
                    )
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                }
            }

            List {
                ForEach(shownItems) { item in
                    WritingImportRow(
                        item: item,
                        isSelected: Binding(
                            get: { selection.contains(item.id) },
                            set: { isOn in
                                if isOn { selection.insert(item.id) } else { selection.remove(item.id) }
                            }
                        )
                    )
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 280)

            HStack(spacing: 12) {
                Button("Tick New and Updated") {
                    selection = Set(items.filter(\.importsByDefault).map(\.id))
                }
                if !pending.plan.detailsOnlyItemIDs.isEmpty {
                    Button("Tick Details-Only Changes") {
                        selection.formUnion(pending.plan.detailsOnlyItemIDs)
                    }
                    .help("Tick every writing whose text is the same as Lamp’s, and only its details differ")
                }
                Button("Untick All") { selection = [] }
                Spacer()
                Toggle("Only files with notes", isOn: $onlyWithNotes)
                .tint(Color.lampAccentMuted)
                    .toggleStyle(.checkbox)
            }
            .controlSize(.small)

            Text("Nothing is written until you import. A file with no id of its own keeps one made from its path in the folder, so importing the folder again updates these writings rather than adding copies.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    onCancel()
                    dismiss()
                }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampSecondary)
                Button(importLabel) {
                    onImport(selection)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.lampProminent)
                .disabled(selection.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
    }

    private var importLabel: String {
        let decks = items.filter { $0.kind == .deck && selection.contains($0.id) }.count
        let writings = selection.count - decks
        let writing = writings == 1 ? "1 Writing" : "\(writings) Writings"
        guard decks > 0 else { return "Import \(writing)" }
        return "Import \(writing) and \(decks == 1 ? "1 Deck" : "\(decks) Decks")"
    }

    static func hasNotes(_ item: LampWritingImportItem) -> Bool {
        !item.errors.isEmpty || !item.warnings.isEmpty || item.action == .conflict
    }
}

private struct WritingImportRow: View {
    let item: LampWritingImportItem
    @Binding var isSelected: Bool

    private var canImport: Bool { item.canImport }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Toggle(isOn: $isSelected) { EmptyView() }
                .tint(Color.lampAccentMuted)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(!canImport)
                VStack(alignment: .leading, spacing: 1) {
                    if item.kind == .deck {
                        Label(item.title, systemImage: "rectangle.on.rectangle")
                            .lineLimit(1)
                    } else {
                        Text(item.title)
                            .lineLimit(1)
                    }
                    Text(item.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    if let facts = Self.deckFacts(item.deck) {
                        Text(facts)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(actionLabel)
                    .font(.caption)
                    .foregroundStyle(item.action == .rejected ? Color.red : .secondary)
            }
            let notes = noteLines
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Text(note.text)
                            .foregroundStyle(note.isError ? Color.red : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption)
                .padding(.leading, 26)
            }
        }
        .padding(.vertical, 2)
        .opacity(canImport || item.action == .rejected ? 1 : 0.6)
    }

    /// A deck row's slides in a line: how many, how many hidden, and the
    /// pictures they show.
    static func deckFacts(_ deck: LampWritingImportDeckSummary?) -> String? {
        guard let deck else { return nil }
        var parts = ["\(deck.slides) slide\(deck.slides == 1 ? "" : "s")"]
        if deck.hiddenSlides > 0 { parts.append("\(deck.hiddenSlides) hidden") }
        if deck.pictures > 0 { parts.append("\(deck.pictures) picture\(deck.pictures == 1 ? "" : "s")") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var actionLabel: String {
        switch item.action {
        case .create: item.kind == .deck ? "New Deck" : "New"
        case .update: "Update"
        case .conflict where item.kind == .deck: "Changed in Slide Studio"
        case .conflict: item.differsInDetailsOnly ? "Details Differ" : "Changed in Lamp"
        case .unchanged: "Unchanged"
        case .rejected: "Can’t import"
        }
    }

    private var noteLines: [(text: String, isError: Bool)] {
        var lines = item.errors.map { ($0, true) }
        if item.action == .conflict, item.kind == .deck {
            lines.append(("The deck in Lamp differs from this file, and may hold changes made in Slide Studio. Tick it to replace it with the file.", false))
        } else if let note = item.conflictNote {
            lines.append((note, false))
        }
        if item.action == .update || item.action == .conflict, !item.changes.isEmpty {
            lines.append(("Differs in: \(item.changes.joined(separator: ", ")).", false))
        }
        lines += item.warnings.map { ($0, false) }
        return lines
    }
}

/// What an import just did, shown once it is done, for the Import window's
/// result sheet.
struct WritingImportReceipt: Identifiable {
    let id = UUID()
    let sourceName: String
    let outcome: LampWritingImportRequests.Outcome
}

/// After an import: each writing that something happened to, or that is in
/// Lamp without all its parts, with each part and whether it arrived, and a
/// button to open what did. Writings left whole as they were (unchanged,
/// unticked, or not importable) are counted in a line rather than listed.
struct WritingImportResultSheet: View {
    let receipt: WritingImportReceipt
    let openWriting: (String) -> Void
    let openDeck: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private var writings: [LampWritingImportRequests.WritingParts] { receipt.outcome.writings }

    private var listed: [LampWritingImportRequests.WritingParts] {
        writings.filter(\.isWorthListing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Imported from \(receipt.sourceName)")
                    .font(.title2.bold())
                    .lineLimit(2)
                Text(Self.summary(of: writings))
                    .foregroundStyle(.secondary)
            }

            if listed.isEmpty {
                Spacer()
            } else {
                List {
                    ForEach(listed) { writing in
                        WritingImportResultRow(
                            writing: writing,
                            openWriting: { openWriting(writing.writingID) },
                            openDeck: writing.deckID.map { id in { openDeck(id) } }
                        )
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 200)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array((receipt.outcome.problems ?? []).enumerated()), id: \.offset) { _, problem in
                    Label {
                        Text(problem)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                if let unlisted = Self.unlistedLine(writings) {
                    Text(unlisted)
                }
                if writings.contains(where: \.deckComesInAgain) {
                    Text("A deck that failed or was refused comes in on its own when you import the same folder again: its writing reads as unchanged, and a deck Lamp does not have yet is ticked.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.lampProminent)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }

    /// The import in a line: how many writings arrived whole, and how many
    /// in part or not at all, of those it did something to.
    static func summary(of writings: [LampWritingImportRequests.WritingParts]) -> String {
        let listed = writings.filter(\.isWorthListing)
        let parts: [(Int, String)] = [
            (listed.filter(\.complete).count, "complete"),
            (listed.filter(\.isPartial).count, "in part"),
            (listed.filter { !$0.complete && !$0.isPartial }.count, "not imported"),
        ]
        let said = parts.compactMap { count, label in count == 0 ? nil : "\(count) \(label)" }
        return said.isEmpty ? "Nothing was imported." : said.joined(separator: " \u{00B7} ")
    }

    /// The writings not listed, counted: unchanged, left unticked, or not
    /// importable.
    static func unlistedLine(_ writings: [LampWritingImportRequests.WritingParts]) -> String? {
        let unlisted = writings.filter { !$0.isWorthListing }
        guard !unlisted.isEmpty else { return nil }
        let counts: [(Int, String)] = [
            (unlisted.filter { $0.manuscript.state == .unchanged }.count, "unchanged"),
            (unlisted.filter { $0.manuscript.state == .notChosen }.count, "left unticked"),
            (unlisted.filter { $0.manuscript.state == .rejected }.count, "that could not be imported"),
        ]
        let said = counts.compactMap { count, label in count == 0 ? nil : "\(count) \(label)" }
        return "Not listed: " + said.joined(separator: ", ") + "."
    }
}

private struct WritingImportResultRow: View {
    let writing: LampWritingImportRequests.WritingParts
    let openWriting: () -> Void
    let openDeck: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(writing.title)
                    .lineLimit(1)
                partLine("Text", writing.manuscript, facts: mediaFacts)
                if let deck = writing.deck {
                    partLine("Deck", deck, facts: slideFacts(deck))
                }
                if let assets = writing.deckAssets, assets.present < assets.expected {
                    Label {
                        Text("Pictures: \(assets.present) of \(assets.expected) in Lamp; missing \((assets.missing ?? []).joined(separator: ", ")).")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if writing.manuscript.arrived {
                    Button("Open", action: openWriting)
                        .help("Open this writing")
                }
                if writing.deck?.arrived == true, let openDeck {
                    Button("Open Deck", action: openDeck)
                        .help("Open this deck in Slide Studio")
                }
            }
            .buttonStyle(.lampSecondary)
            .controlSize(.small)
        }
        .padding(.vertical, 3)
    }

    private var mediaFacts: String? {
        writing.manuscript.media.map { $0 == 1 ? "1 picture or recording" : "\($0) pictures and recordings" }
    }

    private func slideFacts(_ deck: LampWritingImportRequests.WritingParts.Part) -> String? {
        guard let slides = deck.slides else { return nil }
        let hidden = deck.hiddenSlides ?? 0
        return "\(slides) slide\(slides == 1 ? "" : "s")" + (hidden == 0 ? "" : ", \(hidden) hidden")
    }

    private func partLine(
        _ name: String, _ part: LampWritingImportRequests.WritingParts.Part, facts: String?
    ) -> some View {
        Label {
            Text("\(name)\(facts.map { " (\($0))" } ?? ""): \(part.reason)")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            let (symbol, colour) = Self.status(part.state)
            Image(systemName: symbol).foregroundStyle(colour)
                .accessibilityLabel(Self.statusWord(part.state))
        }
        .font(.caption)
    }

    /// Each state's mark: green for in Lamp, orange for left as it was,
    /// red for failed, always with words beside it.
    static func status(_ state: LampWritingImportOutcome.State) -> (String, Color) {
        switch state {
        case .imported, .unchanged: ("checkmark.circle.fill", .green)
        case .refused: ("exclamationmark.triangle.fill", .orange)
        case .failed, .rejected: ("xmark.octagon.fill", .red)
        case .notChosen: ("minus.circle", .secondary)
        }
    }

    static func statusWord(_ state: LampWritingImportOutcome.State) -> String {
        switch state {
        case .imported: "Imported"
        case .unchanged: "Already in Lamp"
        case .refused: "Left as it was"
        case .failed: "Failed"
        case .rejected: "Could not be imported"
        case .notChosen: "Left unticked"
        }
    }
}
