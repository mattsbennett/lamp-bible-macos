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
            ForEach(shelf.sections) { section in
                ModuleShelfHeading(title: section.title)
                ForEach(section.rows) { row in
                    Divider()
                    Button { open(row.moduleID, .here) } label: {
                        ModuleShelfRow(abbreviation: row.abbreviation ?? row.moduleID, name: row.name,
                                       coverage: row.coverageLine, tagsStrongs: row.tagsStrongs)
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
            }
            if !shelf.offers.isEmpty {
                ModuleShelfHeading(title: "Available to Download")
                ForEach(shelf.offers) { offer in
                    Divider()
                    OfferedModuleRow(module: offer, download: download, start: { startDownload(offer) })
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
                    await model.installDownload(named, of: module) {
                        guard attempt == self.attempt else { return false }
                        self.state = .installing
                        return true
                    }
                } else {
                    failure = Self.failure(outcome, of: module)
                }
            } catch {
                failure = "Lamp couldn’t save the download. Check that this Mac has free space, then try again."
            }
            // Cancelled, the row is already back, or on another download.
            guard attempt == self.attempt else { return }
            state = failure.map(State.failed) ?? .idle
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
        cancel()
        if case .failed = state { state = .idle }
    }

    private func received(_ fraction: Double, attempt: Int) {
        guard attempt == self.attempt, case .downloading(let shown) = state, fraction > shown else { return }
        state = .downloading(fraction)
    }

    static func failure(_ outcome: LampModuleDownload.Outcome, of module: LampOfferedModule) -> String? {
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

struct OfferedModuleRow: View {
    let module: LampOfferedModule
    let download: OfferedModuleDownload
    let start: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ModuleShelfLabel(abbreviation: module.abbreviation, name: module.name, detail: detail)
                .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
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
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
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
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        content()
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle(place.displayName)
        .navigationSubtitle(place.subtitle ?? "")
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
            .padding(.bottom, 8)
    }
}

struct ModuleShelfRow: View {
    let abbreviation: String
    let name: String
    let coverage: String?
    var tagsStrongs = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 16) {
            ModuleShelfLabel(abbreviation: abbreviation, name: name, detail: coverage)
            Spacer(minLength: 0)
            if tagsStrongs { StrongsBadge() }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .contentShape(.rect)
        .background(hovered ? Color.lampRowHover : Color.clear, in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius))
        .onHover { hovered = $0 }
    }
}

private struct ModuleShelfLabel: View {
    let abbreviation: String
    let name: String
    let detail: String?

    var body: some View {
        HStack(spacing: 16) {
            Text(abbreviation)
                .font(.system(size: 16, weight: .semibold, design: .serif))
                .frame(width: 88, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .medium))
                if let detail {
                    Text(detail)
                        .font(.system(size: LampMetrics.listDetailSize))
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
        }
    }
}
