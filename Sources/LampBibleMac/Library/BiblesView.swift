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
    var body: some View {
        ModuleShelf(place: .bibles, isEmpty: shelf.sections.isEmpty, emptyTitle: "No Bibles",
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
            Text(abbreviation)
                .font(.system(size: 16, weight: .semibold, design: .serif))
                .frame(width: 88, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .medium))
                if let coverage {
                    Text(coverage)
                        .font(.system(size: LampMetrics.listDetailSize))
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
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
