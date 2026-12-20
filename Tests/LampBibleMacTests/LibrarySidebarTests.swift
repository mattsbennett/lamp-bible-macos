import LampCore
import Testing
@testable import LampBibleMac

struct LibrarySidebarTests {
    @Test func commandsWaitForTheirOwnLibraryInterface() {
        var loading = PendingLibraryCommands()
        var other = PendingLibraryCommands()
        loading.request(.presentations)
        loading.request(.palette)
        loading.request(.recovery)
        #expect(loading.takeReady(interfaceMounted: false, sheetAttached: false).isEmpty)
        #expect(other.takeReady(interfaceMounted: true, sheetAttached: false).isEmpty)
        let ready = loading.takeReady(interfaceMounted: true, sheetAttached: false)
        #expect(ready == [.presentations, .palette, .recovery])
        #expect(loading.takeReady(interfaceMounted: true, sheetAttached: false).isEmpty)
    }

    @Test func recoveryBeepsOnlyWhenHeldBehindASheet() {
        var commands = PendingLibraryCommands()
        var beeps = 0
        commands.request(.recovery, sheetAttached: false) { beeps += 1 }
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) == [.recovery])
        #expect(beeps == 0)

        commands.request(.recovery, sheetAttached: true) { beeps += 1 }
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: true).isEmpty)
        #expect(beeps == 1)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) == [.recovery])
        #expect(beeps == 1)
    }

    @Test func recoveryWaitsForTheSheetToClose() {
        var commands = PendingLibraryCommands()
        commands.request(.recovery)
        commands.request(.recovery)
        commands.request(.palette)
        commands.request(.palette)
        commands.request(.presentations)
        let ready = commands.takeReady(interfaceMounted: true, sheetAttached: true)
        #expect(ready == [.presentations])
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: true).isEmpty)
        let afterClose = commands.takeReady(interfaceMounted: true, sheetAttached: false)
        #expect(afterClose == [.recovery])
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false).isEmpty)
    }

    @Test(arguments: [false, true])
    func groupsMatchThePlacesWithMacViews(aiEnabled: Bool) {
        let available: Set<LampLibraryPlace> = [
            .today, .reader, .search, .bibles, .books, .dictionaries, .commentaries, .plans, .quizzes,
            .writing, .decks, .notesAndHighlights, .chats, .modules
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
        case .reader: .reader
        case .dictionaries: .dictionaries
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

        check(.section(.bibles), study: true, work: myWork)
        check(.section(.books), study: true, work: myWork)
        check(.section(.dictionaries), study: true, work: myWork)
        check(.section(.commentaries), study: true, work: myWork)
        check(.section(.plans), study: true, work: myWork)
        check(.section(.quizzes), study: true, work: myWork)
        check(.section(.devotionals), study: readingAndStudy, work: true)
        check(.section(.presentations), study: readingAndStudy, work: true)
        check(.section(.notesAndHighlights), study: readingAndStudy, work: true)
        check(.section(.chats), study: readingAndStudy, work: true)
        check(.section(.reader), study: readingAndStudy, work: myWork)
        check(.section(.today), study: readingAndStudy, work: myWork)
        check(.section(.search), study: readingAndStudy, work: myWork)
        check(.section(.modules), study: readingAndStudy, work: myWork)
        check(nil, study: readingAndStudy, work: myWork)
    }
}
