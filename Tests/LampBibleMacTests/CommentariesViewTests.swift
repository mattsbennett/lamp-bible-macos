import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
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
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model,
                                    leavePlan: { Issue.record("Left the current reading") }, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(reader.currentLocation == original)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.commentary))
        #expect(pane.commentaryPlace == nil)
        #expect(!pane.isLatestLink(pending))
        #expect(defaults.defaults.string(forKey: preference) == "OLD_John")
    }

    @Test func anUncoveredPassageOpensChapterOneInATranslationThatHasIt() async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        _ = try await fixture.library.install(from: ModuleMediaFixture.translation(id: "JOHN", in: fixture.root))
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let row = try #require(LampCommentaryShelf(model.commentaries).sections.first?.rows.first)
        let reader = ReaderWorkspace()
        reader.start(model: model, at: ReaderLocation(translationID: "OT", bookNumber: 19, chapterNumber: 23))
        let pane = StudyPaneState(defaults: defaults.defaults)
        var left = false
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model,
                                    leavePlan: { left = true }, select: { _ in })
        for await loading in reader.$isLoadingChapter.values where !loading { break }
        #expect(left)
        #expect(reader.currentLocation == ReaderLocation(translationID: "JOHN", bookNumber: 43, chapterNumber: 1))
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
        CommentaryOpen.passage.open(row, in: reader, pane: pane, model: model,
                                    leavePlan: {}, select: { _ in })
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
        CommentaryOpen.introduction.open(row, in: reader, pane: pane, model: model,
                                         leavePlan: {}, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(pane.column == .study)
        #expect(pane.study.showing == .tool(.commentary))
        #expect(reader.selectedVerseReference == 43_003_016)
        #expect(pane.commentaryPlace == .frontMatter(
            CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43), block: nil))
        #expect(defaults.defaults.string(forKey: preference) == "Other")
    }

    @Test func hiddenVolumesAndReferenceCollectionsStayOutOfBothLists() async throws {
        let fixture = try await CommentaryFrontMatterTests.Fixture([
            CommentaryFrontMatterTests.volume, CommentaryFrontMatterTests.olderVolume,
            CommentaryFrontMatterTests.olderVolume.replacingOccurrences(of: "OLD_John", with: "tske")
        ])
        let defaults = TemporaryDefaults("lamp.commentaries.")
        defer { defaults.remove() }
        defaults.defaults.set(["OLD_John"], forKey: "modules.hiddenIDs")
        let model = LibraryModel(library: fixture.library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        #expect(model.commentaries.contains { $0.id == "tske" })
        #expect(model.commentaryChoices.map(\.id) == ["FMX_John"])
        let installed = model.commentaries.map(\.id)
        let choices = model.commentaryChoices.map(\.id)
        #expect(CommentaryPaneContent.paneCommentaryID(
            place: nil, preferred: "tske", installed: installed, choices: choices) == "FMX_John")
        let link = CommentaryNotePlace(moduleID: "tske", bookNumber: 43, chapterNumber: 1, unitID: "word")
        #expect(CommentaryPaneContent.paneCommentaryID(
            place: .note(link), preferred: "FMX_John", installed: installed, choices: choices) == "tske")
        let shelf = LampCommentaryShelf(model.commentaries)
        #expect(shelf.sections.flatMap(\.rows).map(\.moduleID) == ["FMX_John"])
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
