import Combine
import Foundation
import LampCore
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
        pool.claimFirst(for: tabs.selectedID)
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
            let view = BiblesView(shelf: shelf, open: { _, _ in })
            let height = 70 * rows.count + 60 * shelf.sections.count + 48
            try await EditableModuleListsTests().capture(
                view, size: CGSize(width: 760, height: height), dark: dark,
                to: output.appendingPathComponent(dark ? "bibles-dark.png" : "bibles.png"))
        }
    }
}
