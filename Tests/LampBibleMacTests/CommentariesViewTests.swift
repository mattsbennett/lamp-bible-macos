import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SQLite3
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct CommentariesViewTests {
    private let preference = "studyInspector.commentaryModuleID"

    @Test func choosingARowUncoversTheToolAndKeepsTheVerse() async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture([
            CommentaryFrontMatterTests.volume, CommentaryFrontMatterTests.olderVolume
        ])
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let row = try #require(LampCommentaryShelf(model.commentaries).sections.flatMap(\.rows)
            .first { $0.moduleID == "OLD_John" })
        let reader = ReaderWorkspace()
        reader.openReference(43_003_016, translationID: "A")
        let original = reader.currentLocation
        let pane = StudyPaneState(defaults: defaults.defaults)
        pane.showCommentary(CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43))
        pane.tool = "notes"
        pane.column = .chat
        let pending = pane.beginLink()
        var selection = LibrarySection.commentaries
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(reader.currentLocation == original)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.commentary))
        #expect(pane.commentaryPlace == nil)
        #expect(!pane.isLatestLink(pending))
        #expect(defaults.defaults.string(forKey: preference) == "OLD_John")
    }

    @Test(arguments: [true, false])
    func anUncoveredPassageOpensChapterOneInATranslationThatHasIt(inPlan: Bool) async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        _ = try await fixture.library.install(from: ModuleMediaFixture.translation(id: "JOHN", in: fixture.root))
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let row = try #require(LampCommentaryShelf(model.commentaries).sections.first?.rows.first)
        let pool = ReaderTabPool()
        var mode: PlanReadingMode?
        pool.claimFirst(for: pool.currentID, plan: Binding(get: { mode }, set: { mode = $0 }))
        let reader = pool.current
        reader.start(model: model, at: ReaderLocation(translationID: "OT", bookNumber: 19, chapterNumber: 23))
        let pane = StudyPaneState(defaults: defaults.defaults)
        let verses = inPlan ? [19_023_001, 43_001_001] : [19_023_001]
        mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                               readings: verses.enumerated().map { .init(id: $0, startReference: $1, endReference: $1) },
                               activeReadingID: 0)
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model, select: { _ in })
        for await loading in reader.$isLoadingChapter.values where !loading { break }
        #expect(mode?.activeReadingID == (inPlan ? 1 : nil))
        #expect(reader.currentLocation == ReaderLocation(translationID: "JOHN", bookNumber: 43, chapterNumber: 1,
                                                         verseReference: inPlan ? 43_001_001 : nil))
        #expect(reader.chapter?.book.id == 43)
        #expect(pane.column == .study)
        #expect(defaults.defaults.string(forKey: preference) == "FMX_John")
    }

    @Test func aBlankTabStartsAtTheSavedPassage() async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        defaults.defaults.set("A", forKey: "reader.translationID")
        defaults.defaults.set(43, forKey: "reader.bookNumber")
        defaults.defaults.set(3, forKey: "reader.chapterNumber")
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        let shelf = LampCommentaryShelf(try await fixture.library.installedModules())
        let row = try #require(shelf.sections.first?.rows.first)
        let reader = ReaderWorkspace()
        reader.startBlank(model: model)
        let pane = StudyPaneState(defaults: defaults.defaults)
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model, select: { _ in })
        #expect(!reader.isBlank)
        #expect(reader.currentLocation == ReaderLocation(translationID: "A", bookNumber: 43, chapterNumber: 3))
    }

    @Test func readIntroductionOpensTheTopOfTheBookWithoutChangingTheDefault() async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        defaults.defaults.set("Other", forKey: preference)
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let row = try #require(LampCommentaryShelf(model.commentaries).sections.first?.rows.first)
        try #require(row.hasFrontMatter)
        let reader = ReaderWorkspace()
        reader.openReference(43_003_016, translationID: "A")
        let pane = StudyPaneState(defaults: defaults.defaults)
        var selection = LibrarySection.commentaries
        CommentaryOpen.introduction.open(row, in: reader, pane: pane, model: model, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.commentary))
        #expect(reader.selectedVerseReference == 43_003_016)
        #expect(pane.commentaryPlace == .frontMatter(
            CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43), block: nil))
        #expect(defaults.defaults.string(forKey: preference) == "Other")
    }

    @Test func toolAndSettingsOfferBundledReferencesWhileTheShelfOmitsThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("bundle.sqlite")
        var db: OpaquePointer?
        try #require(sqlite3_open(database.path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE modules(id TEXT, type TEXT, name TEXT, series_abbrev TEXT);
            INSERT INTO modules VALUES ('crossrefs', 'commentary', 'Cross References', 'XRef'),
                                       ('tske', 'commentary', 'Treasury', 'TSKe'),
                                       ('hidden', 'commentary', 'Hidden', 'H');
            """
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        try #require(result == SQLITE_OK)
        let archive = root.appendingPathComponent("bundled_modules.db.zlib")
        try LampZlib.compress(fileAt: database, to: archive)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"), bundledModulesArchiveURL: archive)
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        defaults.defaults.set(["hidden"], forKey: "modules.hiddenIDs")
        defaults.defaults.set("tske", forKey: preference)
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let preferred = try #require(defaults.defaults.string(forKey: preference))
        let choices = model.commentaries.map(\.id)
        #expect(choices == ["crossrefs", "tske"])
        #expect(model.commentaryShelf.sections.isEmpty)
        // Modules counts as commentaries only what Commentaries can show.
        let shelves = InstalledModulesView.commentaryShelves(model.modules)
        #expect(shelves.map(\.title) == ["Commentaries", "Cross-References"])
        #expect(shelves.map { $0.modules.map(\.id) } == [["hidden"], ["crossrefs", "tske"]])
        #expect(LampTranslationID.held(preferred, among: choices) == "tske")
        let active = CommentaryPaneContent.activeCommentaryID(preferred: preferred, installed: choices)
        #expect(active == "tske")
        #expect(CommentaryPaneContent.paneCommentaryID(
            place: nil, preferred: preferred, installed: choices) == "tske")
        #expect(CommentaryPaneContent.resolve(
            place: nil, homeModuleID: active, installedModuleIDs: choices, hasChapter: true) == .chapter)
        let link = CommentaryNotePlace(moduleID: "crossrefs", bookNumber: 43, chapterNumber: 1, unitID: "word")
        #expect(CommentaryPaneContent.paneCommentaryID(
            place: .note(link), preferred: preferred, installed: choices) == "crossrefs")
    }

    private func tobitFixture(includeSpanish: Bool) async throws -> CommentaryFrontMatterTests.Fixture {
        let volume = CommentaryFrontMatterTests.olderVolume
            .replacingOccurrences(of: "John", with: "Tobit")
            .replacingOccurrences(of: "43", with: "67")
        let translation = #"""
        {"meta":{"schemaVersion":"1.0","id":"EXT","type":"translation","name":"Extended","abbreviation":"EXT","language":"en","versification":"eng"},
         "books":[{"id":"Tob","name":"Tobit","number":67,"testament":"OT","chapters":[{"chapter":1,"verses":[
           {"v":1,"content":{"text":"The book of the words of Tobit."}}]}]}]}
        """#
        let spanish = translation.replacingOccurrences(of: "EXT", with: "SPA")
            .replacingOccurrences(of: #""en""#, with: #""es""#)
            .replacingOccurrences(of: "Tobit", with: "Tobías")
        return try await CommentaryFrontMatterTests.Fixture(includeSpanish ? [volume, translation, spanish] : [volume, translation])
    }

    @Test func partialCoveragePrefersEnglishWhileReadingSpanish() async throws {
        let fixture = try await tobitFixture(includeSpanish: true)
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        defaults.defaults.set("SPA", forKey: "reader.translationID")
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        #expect(model.bookName(67, in: model.readingTranslationID) == "Tobías")
        #expect(model.commentaryShelf.sections.first?.rows.first?.coverageLine == "Tobit")
    }

    @Test func commentaryOpensBeyondRevelationWithTheTranslationsBookName() async throws {
        let fixture = try await tobitFixture(includeSpanish: false)
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let row = try #require(model.commentaryShelf.sections.first?.rows.first)
        #expect(row.coverageLine == "Tobit")
        let reader = ReaderWorkspace()
        reader.start(model: model, at: ReaderLocation(translationID: "OT", bookNumber: 19, chapterNumber: 23))
        let pane = StudyPaneState(defaults: defaults.defaults)
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model, select: { _ in })
        for await loading in reader.$isLoadingChapter.values where !loading { break }
        #expect(reader.currentLocation == ReaderLocation(translationID: "EXT", bookNumber: 67, chapterNumber: 1))
        #expect(reader.chapter?.book.id == 67)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_COMMENTARIES_CAPTURE"] != nil))
    func fixtureShelfDrawsOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_COMMENTARIES_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let modules = try await fixture.library.installedModules()
        let shelf = LampCommentaryShelf(modules + [
            .init(id: "WBC", kind: .commentary, name: "Whole Bible Commentary", abbreviation: "WBC",
                  commentary: .init(books: Set(1...66))),
            .init(id: "FMX_Rom", kind: .commentary, name: "Front Matter Example on Romans", abbreviation: "FMX",
                  commentary: .init(books: [45], series: "Front Matter Example")),
            .init(id: "GOS", kind: .commentary, name: "Notes on the Gospels", abbreviation: "GOS",
                  commentary: .init(books: [40, 41, 42, 43]))
        ])
        try #require(shelf.sections.flatMap(\.rows).map(\.coverageLine) ==
                     ["Whole Bible", "John", "Romans", "Matthew, Mark, Luke, John"])
        try #require(LibrarySection(place: .commentaries) == .commentaries)
        let introduction = try #require(shelf.sections.flatMap(\.rows).first { $0.hasFrontMatter })
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            let suffix = dark ? "-dark.png" : ".png"
            let actions = CommentariesView(shelf: shelf, open: { _, _ in })
            try await EditableModuleListsTests().capture(
                VStack(alignment: .leading) { actions.menu(for: introduction) }.padding(),
                size: CGSize(width: 220, height: 100), dark: dark,
                to: output.appendingPathComponent("actions" + suffix))
            for (name, content) in [("commentaries", shelf), ("empty", LampCommentaryShelf([]))] {
                try await EditableModuleListsTests().capture(
                    HStack(spacing: 0) {
                        // AppKit's selected material caches as solid black off screen.
                        LibrarySidebar(
                            selection: .constant(nil), aiEnabled: false,
                            readingAndStudyExpanded: .constant(true), myWorkExpanded: .constant(true)
                        ).frame(width: 235)
                        Divider()
                        CommentariesView(shelf: content, open: { _, _ in })
                    },
                    size: CGSize(width: 980, height: 640), dark: dark,
                    to: output.appendingPathComponent(name + suffix))
            }
        }
    }
}
