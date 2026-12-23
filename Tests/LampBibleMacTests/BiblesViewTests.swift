import Combine
import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

@MainActor
struct BiblesViewTests {
    @Test func choosingARowKeepsThePassageInThisTab() {
        let reader = ReaderWorkspace()
        reader.openReference(43_003_016, translationID: "A")
        var selection = LibrarySection.bibles
        BibleOpen.here.open("B", from: reader, addTab: {
            Issue.record("Unexpected new tab")
            return ReaderWorkspace()
        }, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(reader.currentLocation == ReaderLocation(
            translationID: "B", bookNumber: 43, chapterNumber: 3, verseReference: 43_003_016))
    }

    @Test func aNewTabLeavesTheFirstTabInItsTranslation() {
        let pool = ReaderTabPool()
        let first = pool.current
        first.openReference(19_023_004, translationID: "A")
        let location = first.currentLocation
        var tabs = ReaderTabCollection(initialLocation: location)
        pool.claimFirst(for: tabs.selectedID, plan: .constant(nil))
        var selection = LibrarySection.bibles
        BibleOpen.newTab.open("B", from: first, addTab: {
            pool.show(tabs.addBlank()).workspace
        }, select: { selection = $0 })
        #expect(selection == .reader)
        #expect(tabs.tabs.count == 2)
        #expect(first.currentLocation == location)
        #expect(pool.current !== first)
        #expect(pool.current.currentLocation == ReaderLocation(
            translationID: "B", bookNumber: 19, chapterNumber: 23, verseReference: 19_023_004))
    }

    @Test(arguments: [BibleOpen.here, .newTab])
    func choosingACompanionTradesColumnsOnlyInPlace(_ placement: BibleOpen) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = TemporaryDefaults("lamp.bibles.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.defaults.set(ReaderLayoutMode.sideBySide.rawValue, forKey: "reader.layoutMode")
        defaults.defaults.set("KJV,WEB", forKey: "reader.companionTranslationIDs")
        defaults.defaults.set("KJV", forKey: "reader.companionTranslationID")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for id in ["ASV", "KJV", "WEB"] {
            _ = try await library.install(from: ModuleMediaFixture.translation(id: id, in: root))
        }
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let reader = ReaderWorkspace()
        reader.start(model: model, at: ReaderLocation(translationID: "ASV", bookNumber: 43, chapterNumber: 1))
        let destination = placement == .here ? reader : ReaderWorkspace()
        placement.open("KJV", from: reader, addTab: {
            destination.startBlank(model: model)
            return destination
        }, select: { _ in })
        for await loading in destination.$isLoadingChapter.values where !loading { break }
        #expect(destination.chapter?.translationID == "KJV")
        if placement == .here {
            #expect(defaults.defaults.string(forKey: "reader.companionTranslationIDs") == "ASV,WEB")
        } else {
            #expect(defaults.defaults.string(forKey: "reader.companionTranslationIDs") == "KJV,WEB")
            #expect(defaults.defaults.string(forKey: "reader.companionTranslationID") == "KJV")
            for await loading in reader.$isLoadingChapter.values where !loading { break }
            #expect(reader.selectedTranslationID == "ASV")
            let companions = model.readerCompanions
            #expect(companions.translations(beside: reader.selectedTranslationID, in: model).map(\.id) == ["KJV", "WEB"])
            #expect(companions.translations(beside: destination.selectedTranslationID, in: model).map(\.id) == ["WEB"])
        }
    }

    @Test func aBlankTabUsesTheLibraryBookAndChapter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = TemporaryDefaults("lamp.bibles.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.defaults.set(43, forKey: "reader.bookNumber")
        defaults.defaults.set(2, forKey: "reader.chapterNumber")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("T.lamp")
        let json = #"""
        {"meta":{"schemaVersion":"1.0","id":"T","type":"translation","name":"Text","abbreviation":"T","language":"en","versification":"eng"},
         "books":[{"id":"Gen","name":"Genesis","number":1,"testament":"OT","chapters":[
           {"chapter":1,"verses":[{"v":1,"content":{"text":"Beginning"}}]}]},
           {"id":"John","name":"John","number":43,"testament":"NT","chapters":[
           {"chapter":1,"verses":[{"v":1,"content":{"text":"Word"}}]},
           {"chapter":2,"verses":[{"v":1,"content":{"text":"Cana"}}]}]}]}
        """#
        _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "T.json", destinationURL: file)
        _ = try await library.install(from: file)
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        let reader = ReaderWorkspace()
        reader.startBlank(model: model)
        BibleOpen.here.open("T", from: reader, addTab: { reader }, select: { _ in })
        for await loading in reader.$isLoadingChapter.values where !loading { break }
        #expect(reader.chapter?.book.id == 43)
        #expect(reader.chapter?.number == 2)
    }

    /// Gone here and not written down, it would come back at the next sync.
    @Test func aTranslationWhoseRemovalCannotBeRecordedStays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = TemporaryDefaults("lamp.bibles.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.install(from: ModuleMediaFixture.translation(id: "JOHN", in: root))
        let module = try #require(try await library.installedModules().first { $0.id == "JOHN" })
        let queue = LampSyncRemovedModules.url(inLibraryAt: library.rootURL)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: false)
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        func removing() async throws -> Bool {
            model.errorMessage = nil
            model.remove(module)
            while model.errorMessage == nil {
                if try await !library.installedModules().contains(where: { $0.id == "JOHN" }) { return true }
                await Task.yield()
            }
            return false
        }
        #expect(try await !removing())
        try FileManager.default.removeItem(at: queue)
        #expect(try await removing())
        #expect(LampSyncRemovedModules.load(fromLibraryAt: library.rootURL).removedAt.count == 1)
    }

    @Test func aMissingBookUsesTheReadersTranslationSwitch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = TemporaryDefaults("lamp.bibles.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.install(from: ModuleMediaFixture.translation(id: "JOHN", in: root))
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        let reader = ReaderWorkspace()
        reader.startBlank(model: model)
        let source = ReaderWorkspace()
        source.openReference(1_002_003, translationID: "A")
        BibleOpen.newTab.open("JOHN", from: source, addTab: { reader }, select: { _ in })
        for await loading in reader.$isLoadingChapter.values where !loading { break }
        #expect(!reader.isBlank)
        #expect(reader.missingBook == nil)
        #expect(reader.currentLocation == ReaderLocation(translationID: "JOHN", bookNumber: 43, chapterNumber: 1))
        #expect(reader.chapter?.book.id == 43)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_BIBLES_CAPTURE"] != nil))
    func bundledShelfDrawsOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_BIBLES_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lamp-bible-modules/modules_db/bundled_modules.db.zlib")
        let library = LampLibrary(rootURL: root, bundledModulesArchiveURL: archive)
        let shelf = LampBibleShelf(try await library.installedModules())
        let rows = shelf.sections.flatMap(\.rows)
        try #require(!rows.isEmpty)
        #expect(rows.first { $0.moduleID == "Brenton" }?.coverageLine == "Old Testament only")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = BiblesView(
                shelf: shelf, download: OfferedModuleDownload(), startDownload: { _ in }, open: { _, _ in })
            let height = 70 * rows.count + 60 * shelf.sections.count + 48
            try await EditableModuleListsTests().capture(
                view, size: CGSize(width: 760, height: height), dark: dark,
                to: output.appendingPathComponent(dark ? "bibles-dark.png" : "bibles.png"))
        }
    }
}
