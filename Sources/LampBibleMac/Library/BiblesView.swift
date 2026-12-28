import Foundation
import LampCore
import LampModuleKit
import SwiftUI

enum BibleOpen {
    case here, newTab

    @MainActor
    func open(
        _ moduleID: String, from reader: ReaderWorkspace,
        addTab: () -> ReaderWorkspace, select: (LibrarySection) -> Void
    ) {
        reader.switchTranslation(to: moduleID, in: self == .newTab ? addTab() : nil)
        select(.reader)
    }
}

struct BiblesView: View {
    let shelf: LampBibleShelf
    let download: OfferedModuleDownload
    let startDownload: (LampOfferedModule) -> Void
    let open: (String, BibleOpen) -> Void
    var body: some View {
        ModuleShelf(place: .bibles, isEmpty: shelf.sections.isEmpty && shelf.offers.isEmpty, emptyTitle: "No Bibles",
                    emptyMessage: "Add a translation or show a hidden one in Modules.") {
            ModuleShelfSections(sections: shelf.sections, title: \.title, rows: \.rows) { row, position in
                Button { open(row.moduleID, .here) } label: {
                    OpenModuleCard(moduleID: row.moduleID, abbreviation: row.abbreviation, name: row.name,
                                    coverage: row.coverageLine, tagsStrongs: row.tagsStrongs, position: position)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Open in New Tab", systemImage: "plus.square.on.square") {
                        open(row.moduleID, .newTab)
                    }
                    Divider()
                    ModuleShelfInfo(moduleID: row.moduleID)
                }
            }
            if !shelf.offers.isEmpty {
                ModuleShelfHeading(title: "Available to Download")
                VStack(spacing: ModuleShelfLayout.spacing) {
                    ForEach(shelf.offers) { offer in
                        OfferedModuleCard(module: offer, download: download, start: { startDownload(offer) })
                    }
                }
            }
        }
    }
}

/// An offered module's download, from being asked for to being installed.
@MainActor
@Observable
final class OfferedModuleDownload {
    enum State: Equatable {
        case idle, downloading(Double)
        /// Downloaded, and waiting its turn to go in: it can still be cancelled.
        case waiting
        case installing
        /// What stopped it, in a sentence for the row.
        case failed(String)
    }

    typealias Fetch = @Sendable (
        _ module: LampOfferedModule, _ folder: URL, _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LampModuleDownload.Outcome

    /// Puts the downloaded file in, in its turn, and returns once the library
    /// is read again. `begin` is asked as it is about to go in, and false
    /// leaves it out.
    typealias Install = @MainActor (_ file: URL, _ begin: @escaping () -> Bool) async -> Void

    private(set) var state = State.idle
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What was last asked for.
    @ObservationIgnored private var module: LampOfferedModule?
    /// Counts the downloads asked for: progress is told late, and one
    /// cancelled may still have some to tell.
    @ObservationIgnored private var attempt = 0

    /// A test gives a `fetch` that needs no network.
    init(fetch: @escaping Fetch = { module, folder, progress in
        try await LampModuleDownload(folder: folder).fetch(module, progress: progress)
    }) {
        self.fetch = fetch
    }

    @discardableResult
    func start(_ module: LampOfferedModule, into model: LibraryModel) -> Task<Void, Never>? {
        start(module, failure: { Self.failure($0, of: module) }) { file, begin in
            await model.installDownload(file, of: module, begin: begin)
        }
    }

    /// `failure` says what stopped a download, nil for one that is ready.
    @discardableResult
    func start(
        _ module: LampOfferedModule, failure sentence: @escaping (LampModuleDownload.Outcome) -> String?,
        install: @escaping Install
    ) -> Task<Void, Never>? {
        switch state {
        case .downloading, .waiting, .installing: return task
        case .idle, .failed: break
        }
        attempt += 1
        let attempt = attempt
        state = .downloading(0)
        self.module = module
        let task = Task { [fetch] in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-offer-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var failure: String?
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let outcome = try await fetch(module, folder) { fraction in
                    Task { @MainActor in self.received(fraction, attempt: attempt) }
                }
                try Task.checkCancellation()
                if case .ready(let file) = outcome {
                    // Named for the reader: a failed install names the file.
                    let named = folder.appendingPathComponent("\(module.name).lamp")
                    try FileManager.default.moveItem(at: file, to: named)
                    state = .waiting
                    await install(named) {
                        guard attempt == self.attempt else { return false }
                        self.state = .installing
                        return true
                    }
                } else {
                    failure = sentence(outcome)
                }
            } catch {
                failure = "Lamp couldn’t save the download. Check that this Mac has free space, then try again."
            }
            // Cancelled, the row is already back, or on another download.
            guard attempt == self.attempt else { return }
            if let failure {
                state = .failed(failure)
            } else if case .failed = state {
                // The install has said why (`installFailed`).
            } else {
                state = .idle
            }
        }
        self.task = task
        return task
    }

    func cancel() {
        switch state {
        case .downloading, .waiting: break
        case .idle, .installing, .failed: return
        }
        attempt += 1
        task?.cancel()
        state = .idle
    }

    /// It has come another way, by sync or from a file: a download still
    /// running stops, and one that failed has nothing left to say.
    func stop(ifHeldAmong translationIDs: [String]) {
        guard let module, module.isHeld(among: translationIDs) else { return }
        stop()
    }

    /// The same, for a caller that has seen it come.
    func stop() {
        cancel()
        if case .failed = state { state = .idle }
    }

    /// For an `install` to say why the file couldn't go in, where the row is
    /// to show it.
    func installFailed(_ sentence: String) {
        guard state == .installing else { return }
        state = .failed(sentence)
    }

    private func received(_ fraction: Double, attempt: Int) {
        guard attempt == self.attempt, case .downloading(let shown) = state, fraction > shown else { return }
        state = .downloading(fraction)
    }

    nonisolated static func failure(_ outcome: LampModuleDownload.Outcome, of module: LampOfferedModule) -> String? {
        switch outcome {
        case .ready: nil
        case .offline: "You’re offline. Connect to the internet, then try again."
        case .notOfferedHere: "Lamp doesn’t offer the \(module.name) in your country."
        case .regionUnknown: "Lamp couldn’t tell which country you’re in, so it can’t offer this download."
        case .damaged: "The download didn’t arrive whole. Try again."
        case .tryLater: "The download isn’t available right now. Try again later."
        }
    }
}

/// The downloads of the dictionaries' editions with pictures, one for each:
/// they run side by side, and go in one at a time.
///
/// Not observed itself. A view asks for a download as it draws, which may
/// make it, and watches that download's state.
@MainActor
final class PictureEditionDownloads {
    private let fetch: OfferedModuleDownload.Fetch
    private var downloads: [LampExactID: OfferedModuleDownload] = [:]

    /// A test gives a `fetch` that needs no network.
    init(fetch: @escaping OfferedModuleDownload.Fetch = { module, folder, progress in
        try await LampModuleDownload(folder: folder).fetch(module, progress: progress)
    }) {
        self.fetch = fetch
    }

    func download(for edition: LampPictureEdition) -> OfferedModuleDownload {
        let id = LampExactID(edition.moduleID)
        if let download = downloads[id] { return download }
        let download = OfferedModuleDownload(fetch: fetch)
        downloads[id] = download
        return download
    }

    /// Nothing starts for an edition that isn't offered.
    @discardableResult
    func start(_ edition: LampPictureEdition, into model: LibraryModel) -> Task<Void, Never>? {
        guard model.offeredPictureEditions.contains(edition) else { return nil }
        let download = download(for: edition)
        return download.start(edition.download, failure: Self.failure) { file, begin in
            // The alert that says it too goes as the next install starts, or
            // the library is read again. The row keeps it, unless the
            // dictionary went in and only some pictures didn't.
            if let failure = await model.installPictures(file, of: edition, begin: begin),
               model.offeredPictureEditions.contains(edition) {
                download.installFailed(failure)
            }
        }
    }

    /// The rest have come another way, by sync or from a file.
    func stop(exceptOffered offered: [LampPictureEdition]) {
        let offered = Set(offered.map { LampExactID($0.moduleID) })
        for (id, download) in downloads where !offered.contains(id) { download.stop() }
    }

    /// These are offered in every country, so a refusal is said as any other
    /// failure of the server's.
    nonisolated static func failure(_ outcome: LampModuleDownload.Outcome) -> String? {
        switch outcome {
        case .ready: nil
        case .offline: "You’re offline. Connect to the internet, then try again."
        case .damaged: "The download didn’t arrive whole. Try again."
        case .notOfferedHere, .regionUnknown, .tryLater:
            "The pictures aren’t available right now. Try again later."
        }
    }
}

/// A module to be had for the asking. The card itself does nothing: its button does.
struct OfferedModuleCard: View {
    let module: LampOfferedModule
    let download: OfferedModuleDownload
    let start: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                label
                Spacer(minLength: 0)
                controls
            }
            VStack(alignment: .leading, spacing: 10) {
                label
                HStack(spacing: 16) { controls }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .lampCard(padding: ModuleShelfLayout.cardPadding)
    }

    private var label: some View {
        ModuleShelfLabel(moduleID: module.id, abbreviation: module.abbreviation, name: module.name, detail: detail)
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var controls: some View {
        switch download.state {
        case .idle, .failed:
            Button("Download", systemImage: "arrow.down.circle", action: start)
                .accessibilityLabel("Download \(module.name)")
        case .downloading(let fraction):
            ProgressView(value: min(fraction, 1))
                .frame(width: 120)
                .accessibilityLabel("Downloading \(module.name)")
            Button("Cancel", action: download.cancel)
        case .waiting:
            ProgressView().controlSize(.small)
            Button("Cancel", action: download.cancel)
        case .installing:
            ProgressView().controlSize(.small)
        }
    }

    private var detail: String {
        switch download.state {
        case .idle: "Free download · \(Int((Double(module.size) / 1_000_000).rounded())) MB"
        case .downloading: "Downloading…"
        case .waiting, .installing: "Installing…"
        case .failed(let sentence): sentence
        }
    }
}

struct ModuleShelf<Content: View>: View {
    let place: LampLibraryPlace
    let isEmpty: Bool
    let emptyTitle: String
    let emptyMessage: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: place.systemImage, description: Text(emptyMessage))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        content()
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 1_180)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .placeChrome {
            $0.navigationTitle(place.displayName)
                .navigationSubtitle(place.subtitle ?? "")
        }
    }
}

struct ModuleShelfInfo: View {
    let moduleID: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Get Info", systemImage: "info.circle") {
            openWindow(id: "module-info", value: ModuleInfoRequest(moduleID: moduleID))
        }
    }
}

struct ModuleShelfHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 24)
            .padding(.bottom, 12)
    }
}

enum ModuleShelfLayout {
    static let spacing: CGFloat = 14
    static let cardPadding: CGFloat = 12
    static let columns = [GridItem(.adaptive(minimum: 280), spacing: spacing, alignment: .top)]
}

/// A shelf's sections, each a heading over a grid of cards. A card is given
/// its place on the whole page, so that no two neighbours share a binding.
struct ModuleShelfSections<Section: Identifiable, Row: Identifiable, Card: View>: View {
    let sections: [Section]
    let title: (Section) -> String
    let rows: (Section) -> [Row]
    @ViewBuilder let card: (Row, _ position: Int) -> Card

    var body: some View {
        ForEach(placed, id: \.section.id) { placed in
            ModuleShelfHeading(title: title(placed.section))
            LazyVGrid(columns: ModuleShelfLayout.columns, spacing: ModuleShelfLayout.spacing) {
                ForEach(placed.rows, id: \.row.id) { card($0.row, $0.position) }
            }
        }
    }

    var placed: [(section: Section, rows: [(row: Row, position: Int)])] {
        var next = 0
        return sections.map { section in
            (section, rows(section).map { row in
                defer { next += 1 }
                return (row, next)
            })
        }
    }
}

/// A module that opens when clicked, drawn as the Books shelf draws a book
/// to go on with. As rows between rules, these read as a printed table: only
/// the pointer over one showed that it did anything.
struct OpenModuleCard: View {
    let moduleID: String
    let abbreviation: String?
    let name: String
    let coverage: String?
    var tagsStrongs = false
    let position: Int
    @State private var hovered = false

    var body: some View {
        ModuleShelfLabel(moduleID: moduleID, abbreviation: abbreviation ?? moduleID, name: name,
                         detail: coverage, tagsStrongs: tagsStrongs, position: position)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(ModuleShelfLayout.cardPadding)
            .background(hovered ? Color.lampRowHover : Color.clear,
                        in: RoundedRectangle(cornerRadius: LampMetrics.cardRadius, style: .continuous))
            .lampCard(padding: 0)
            .contentShape(.rect(cornerRadius: LampMetrics.cardRadius))
            .onHover { hovered = $0 }
            // The card cuts a long list of books short.
            .help([name, coverage].compactMap(\.self).joined(separator: "\n"))
    }
}

private struct ModuleShelfLabel: View {
    let moduleID: String
    let abbreviation: String
    let name: String
    let detail: String?
    var tagsStrongs = false
    var position: Int?

    var body: some View {
        HStack(spacing: 14) {
            LibraryCover(monogram: abbreviation, title: name, seed: moduleID, width: 40, shelfPosition: position)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .semibold))
                    .lineLimit(2)
                    // The cover, which shows the abbreviation, isn't spoken.
                    .accessibilityLabel(abbreviation == name ? name : "\(abbreviation), \(name)")
                HStack(spacing: 6) {
                    if let detail {
                        Text(detail)
                            .font(.system(size: LampMetrics.listDetailSize))
                            .foregroundStyle(Color.lampSecondaryText)
                            // What stopped a download is told whole.
                            .lineLimit(position == nil ? nil : 2)
                    }
                    if tagsStrongs { StrongsBadge().fixedSize() }
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
