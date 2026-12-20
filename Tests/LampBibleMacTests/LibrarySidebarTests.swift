import LampCore
import Testing
@testable import LampBibleMac

struct LibrarySidebarTests {
    @Test(arguments: [false, true])
    func groupsMatchThePlacesWithMacViews(aiEnabled: Bool) {
        let available: Set<LampLibraryPlace> = [
            .today, .reader, .search, .books, .plans, .quizzes, .writing, .decks, .modules
        ]
        let groups = LibrarySection.groups(aiEnabled: aiEnabled)
        #expect(groups == LampLibraryPlaces.groups(available: available, aiEnabled: aiEnabled))
        for place in groups.flatMap(\.places) {
            #expect(LibrarySection(place: place)?.place == place)
        }
    }

    @Test(arguments: LampApplicationSection.allCases)
    func sectionLinksSelectTheMacView(link: LampApplicationSection) {
        let expected: LibrarySection = switch link {
        case .today: .today
        case .reader, .dictionaries: .reader
        case .search: .search
        case .books: .books
        case .plans: .plans
        case .quizzes: .quizzes
        case .devotionals: .devotionals
        case .decks: .presentations
        case .modules: .modules
        }
        #expect(LibrarySection(link: link) == expected)
    }

    @Test func selectionRevealsOnlyItsCollapsibleGroup() {
        #expect(LibrarySelection.groupToExpand(for: .section(.books)) == .readingAndStudy)
        #expect(LibrarySelection.groupToExpand(for: .section(.quizzes)) == .readingAndStudy)
        #expect(LibrarySelection.groupToExpand(for: .section(.devotionals)) == .myWork)
        #expect(LibrarySelection.groupToExpand(for: .section(.presentations)) == .myWork)
        #expect(LibrarySelection.groupToExpand(for: .section(.reader)) == nil)
        #expect(LibrarySelection.groupToExpand(for: .section(.modules)) == nil)
        #expect(LibrarySelection.groupToExpand(for: nil) == nil)
    }
}
