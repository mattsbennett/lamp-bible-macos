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

    @Test(arguments: [false, true], [false, true])
    func selectionRevealsOnlyItsCollapsibleGroup(readingAndStudy: Bool, myWork: Bool) {
        func check(_ selection: LibrarySelection?, study expectedStudy: Bool, work expectedWork: Bool) {
            let expanded = LibrarySelection.expansion(
                for: selection, readingAndStudy: readingAndStudy, myWork: myWork
            )
            #expect(expanded.readingAndStudy == expectedStudy)
            #expect(expanded.myWork == expectedWork)
        }

        check(.section(.books), study: true, work: myWork)
        check(.section(.plans), study: true, work: myWork)
        check(.section(.quizzes), study: true, work: myWork)
        check(.section(.devotionals), study: readingAndStudy, work: true)
        check(.section(.presentations), study: readingAndStudy, work: true)
        check(.section(.reader), study: readingAndStudy, work: myWork)
        check(.section(.today), study: readingAndStudy, work: myWork)
        check(.section(.search), study: readingAndStudy, work: myWork)
        check(.section(.modules), study: readingAndStudy, work: myWork)
        check(nil, study: readingAndStudy, work: myWork)
    }
}
