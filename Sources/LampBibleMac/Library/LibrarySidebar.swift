import LampCore
import SwiftUI

/// Raw values identify Mac sections. The place supplies the visible name.
enum LibrarySection: String, CaseIterable, Hashable {
    case today = "Today"
    case reader = "Reader"
    case books = "Books"
    case plans = "Reading Plans"
    case devotionals = "Writing"
    case presentations = "Presentations"
    case quizzes = "Quizzes"
    case search = "Search"
    case modules = "Modules"

    var place: LampLibraryPlace {
        switch self {
        case .today: .today
        case .reader: .reader
        case .search: .search
        case .books: .books
        case .plans: .plans
        case .quizzes: .quizzes
        case .devotionals: .writing
        case .presentations: .decks
        case .modules: .modules
        }
    }

    private static let byPlace = Dictionary(uniqueKeysWithValues: allCases.map { ($0.place, $0) })

    static func groups(aiEnabled: Bool) -> [LampLibraryPlaces.Group] {
        LampLibraryPlaces.groups(available: Set(byPlace.keys), aiEnabled: aiEnabled)
    }

    init?(place: LampLibraryPlace) {
        guard let section = Self.byPlace[place] else { return nil }
        self = section
    }

    init(link: LampApplicationSection) {
        // A Dictionaries & Lexicons link opens the Reader on Mac.
        self = Self(place: link.libraryPlace) ?? .reader
    }
}

enum LibrarySelection: Hashable {
    case section(LibrarySection)

    static func expansion(
        for selection: Self?, readingAndStudy: Bool, myWork: Bool
    ) -> (readingAndStudy: Bool, myWork: Bool) {
        guard case let .section(section) = selection else { return (readingAndStudy, myWork) }
        let group = section.place.group
        return (readingAndStudy || group == .readingAndStudy, myWork || group == .myWork)
    }
}

struct LibrarySidebar: View {
    @Binding var selection: LibrarySelection?
    let aiEnabled: Bool
    @Binding var showingRecoveryCopies: Bool
    @Environment(\.openWindow) private var openWindow
    @Binding var readingAndStudyExpanded: Bool
    @Binding var myWorkExpanded: Bool

    /// The system heading grey fades into the sidebar, especially in dark mode.
    static func sidebarHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.lampSecondaryText)
    }

    var body: some View {
        // Keep the actions below the scrolling rows on the same sidebar tint.
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(LibrarySection.groups(aiEnabled: aiEnabled)) { group in
                    switch group.id {
                    case .top:
                        rows(group)
                    case .readingAndStudy:
                        section(group, isExpanded: $readingAndStudyExpanded)
                    case .myWork:
                        section(group, isExpanded: $myWorkExpanded)
                    case .modules:
                        Section {
                            rows(group)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
                .padding([.horizontal, .bottom])

            Button {
                showingRecoveryCopies = true
            } label: {
                Label("Recovery Copies…", systemImage: "clock.arrow.circlepath")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            .help("Recover unsaved text or copies of writings no longer in the library")

            Button {
                openWindow(id: "add-to-library")
            } label: {
                Label("Import or Create…", systemImage: "plus.square.on.square")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding()
        }
        .background(Color.lampSidebarTint)
        .navigationTitle("Lamp Bible")
        .navigationSplitViewColumnWidth(min: 210, ideal: 235, max: 300)
    }

    private func section(_ group: LampLibraryPlaces.Group, isExpanded: Binding<Bool>) -> some View {
        Section {
            if isExpanded.wrappedValue {
                rows(group)
            }
        } header: {
            LampDisclosureHeading(isExpanded: isExpanded) {
                Self.sidebarHeading(group.title ?? "")
            }
        }
    }

    private func rows(_ group: LampLibraryPlaces.Group) -> some View {
        ForEach(group.places) { place in
            if let section = LibrarySection(place: place) {
                Label(place.displayName, systemImage: place.systemImage)
                    .tag(LibrarySelection.section(section))
            }
        }
    }
}
