import LampCore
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
    let open: (String, BibleOpen) -> Void
    @Environment(\.openWindow) private var openWindow
    private let place = LampLibraryPlace.bibles

    var body: some View {
        Group {
            if shelf.sections.isEmpty {
                ContentUnavailableView(
                    "No Bibles", systemImage: place.systemImage,
                    description: Text("Add a translation or show a hidden one in Modules.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shelf.sections) { section in
                            Text(section.title)
                                .font(.title2.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 24)
                                .padding(.bottom, 8)
                            ForEach(section.rows) { row in
                                Divider()
                                Button { open(row.moduleID, .here) } label: {
                                    BibleRow(row: row)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Open in New Tab", systemImage: "plus.square.on.square") {
                                        open(row.moduleID, .newTab)
                                    }
                                    Divider()
                                    Button("Get Info", systemImage: "info.circle") {
                                        openWindow(id: "module-info", value: ModuleInfoRequest(moduleID: row.moduleID))
                                    }
                                }
                            }
                        }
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

private struct BibleRow: View {
    let row: LampBibleShelf.Row
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 16) {
            Text(row.abbreviation ?? row.moduleID)
                .font(.system(size: 16, weight: .semibold, design: .serif))
                .frame(width: 88, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .medium))
                if let coverage = row.coverageLine {
                    Text(coverage)
                        .font(.system(size: LampMetrics.listDetailSize))
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
            Spacer(minLength: 0)
            if row.tagsStrongs { StrongsBadge() }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .contentShape(.rect)
        .background(hovered ? Color.lampRowHover : Color.clear, in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius))
        .onHover { hovered = $0 }
    }
}
