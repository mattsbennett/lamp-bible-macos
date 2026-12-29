import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Several reader windows and tabs over one library: what each shows as it
/// comes forward.
@MainActor
struct ReaderWindowsTests {
    private typealias Books = [(name: String, number: Int, chapters: Int)]
    private static let john: Books = [("John", 43, 3), ("Acts", 44, 1)]
    private let first = 43_001_001

    private func withLibrary(
        _ held: [(id: String, books: Books)], default preferred: String? = nil,
        _ check: (LibraryModel, URL, UserDefaults) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.reader-windows.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        temporary.defaults.set(preferred, forKey: "reader.defaultTranslationID")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for (id, books) in held {
            _ = try await library.install(from: ModuleMediaFixture.translation(id: id, in: root, books: books))
        }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        try await check(model, root, temporary.defaults)
    }

    /// In John, where no book is given.
    private func place(_ id: String, _ chapter: Int, verse: Int? = nil) -> ReaderLocation {
        place(id, 43, chapter, verse: verse)
    }

    private func place(_ id: String, _ book: Int, _ chapter: Int, verse: Int? = nil) -> ReaderLocation {
        ReaderLocation(translationID: id, bookNumber: book, chapterNumber: chapter, verseReference: verse)
    }

    /// Waits for the read under way, and any that takes its place.
    private func isRead(_ reader: ReaderWorkspace) async {
        while let read = reader.chapterRead {
            await read.value
            if reader.chapterRead == read { break }
        }
    }

    private func window(on place: ReaderLocation, _ model: LibraryModel) async -> ReaderWorkspace {
        let reader = ReaderWorkspace()
        reader.start(model: model, at: place)
        await isRead(reader)
        return reader
    }

    private func highlight(_ reference: Int, in id: String, _ model: LibraryModel) async throws {
        let set = try await model.library.ensureDefaultHighlightSet(translationID: id)
        try await model.saveVerseHighlight(
            reference: reference, startOffset: 0, endOffset: 2, style: .highlight,
            color: "FFCC00", setID: set.id, translationID: id)
    }

    private func write(_ note: String, on reference: Int, _ model: LibraryModel) async throws {
        try await model.savePersonalNote(
            reference: reference, title: nil, content: note, verseReferences: [], footnotes: [])
    }

    /// The highlights drawn on the verse in `id`, and whether it has a note.
    private func marks(_ id: String, _ model: LibraryModel) -> [Int] {
        [model.personalHighlights(for: first, in: id).count, model.hasPersonalNote(for: first) ? 1 : 0]
    }

    // MARK: Highlights and notes

    @Test(.timeLimit(.minutes(5)))
    func aMarkMadeOrDeletedOutlastsAnotherWindowsTurn() async throws {
        try await withLibrary([("BSB", Self.john)]) { model, _, _ in
            let near = await window(on: place("BSB", 1), model), far = await window(on: place("BSB", 2), model)
            near.becomeActive(in: model)
            #expect(marks("BSB", model) == [0, 0])
            try await highlight(first, in: "BSB", model)
            try await write("Here", on: first, model)
            /// The other window comes forward, then this one again.
            @MainActor func turn(_ expected: [Int], _ name: Comment) async {
                far.becomeActive(in: model)
                #expect(marks("BSB", model) == expected, name)
                await isRead(far)
                near.becomeActive(in: model)
                // At once, and as the read beneath it comes in.
                #expect(marks("BSB", model) == expected, name)
                await isRead(near)
                #expect(marks("BSB", model) == expected, name)
            }
            await turn([1, 1], "made")
            // Read with the marks, and now without them.
            try await model.deleteVerseHighlight(try #require(model.personalHighlights(for: first).first))
            try await write("", on: first, model)
            await turn([0, 0], "deleted")
        }
    }

    /// The chapters a window read lately show at once, as they were read.
    @Test(.timeLimit(.minutes(5)))
    func goingBackToAChapterKeepsAMarkMadeInIt() async throws {
        try await withLibrary([("BSB", Self.john)]) { model, _, _ in
            let reader = await window(on: place("BSB", 1), model)
            reader.becomeActive(in: model)
            try await highlight(first, in: "BSB", model)
            reader.selectChapter(2)
            await isRead(reader)
            reader.selectChapter(1)
            #expect(marks("BSB", model) == [1, 0])
            await isRead(reader)
            #expect(marks("BSB", model) == [1, 0])
        }
    }

    /// Only the reader the library follows reads again as a sync comes in.
    @Test(.timeLimit(.minutes(5)))
    func aWindowComingForwardShowsWhatASyncChangedAndKeepsStill() async throws {
        try await withLibrary([("BSB", Self.john)]) { model, _, _ in
            let near = await window(on: place("BSB", 1), model), far = await window(on: place("BSB", 2), model)
            let nowhere = await window(on: place("BSB", 40, 1), model)
            try #require(nowhere.missingBook == 40)
            near.becomeActive(in: model)
            try await highlight(first, in: "BSB", model)
            far.becomeActive(in: model)
            await isRead(far)
            let key = try #require(model.personalHighlights(for: first).first).key
            try await model.library.deleteVerseHighlight(key: key)
            try await model.library.setPersonalVerseNote(reference: first, content: "From the phone")
            await model.refresh(quiet: true).value
            await isRead(far)

            var loading: [Bool] = [], chapters: [Int?] = [], missing: [Int?] = []
            let watched = [
                near.$isLoadingChapter.sink { loading.append($0) },
                near.$contents.sink { chapters.append($0.chapter?.number) },
                nowhere.$missingBook.sink { missing.append($0) },
                nowhere.$isLoadingChapter.sink { loading.append($0) },
            ]
            defer { watched.forEach { $0.cancel() } }
            near.becomeActive(in: model)
            await isRead(near)
            #expect(marks("BSB", model) == [0, 1])
            nowhere.becomeActive(in: model)
            await isRead(nowhere)
            #expect(loading == [false, false] && missing == [40])
            #expect(chapters.allSatisfy { $0 == 1 })

            // With nothing changed since, a window coming forward reads and publishes nothing.
            var changes = 0
            let read = near.chapterRead
            let watching = near.objectWillChange.sink { changes += 1 }
            defer { watching.cancel() }
            near.becomeActive(in: model)
            #expect(near.chapterRead == read && changes == 0)
        }
    }

    /// The library holds one translation's highlights for a chapter.
    @Test(.timeLimit(.minutes(5)))
    func twoTranslationsOfAChapterEachShowTheirOwnHighlights() async throws {
        try await withLibrary([("BSB", Self.john), ("ESV", Self.john)]) { model, _, _ in
            for id in ["BSB", "ESV"] {
                let set = try await model.library.ensureDefaultHighlightSet(translationID: id)
                try await model.library.saveVerseHighlight(
                    translationID: id, reference: first, startOffset: 0, endOffset: 2, color: "FFCC00", setID: set.id)
            }
            await model.refreshNow()
            let one = await window(on: place("BSB", 1), model), other = await window(on: place("ESV", 1), model)
            for _ in 0..<2 {
                one.becomeActive(in: model)
                #expect(marks("BSB", model) == [1, 0])
                other.becomeActive(in: model)
                #expect(marks("ESV", model) == [1, 0])
            }
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func aMarkSavedWhileTheChapterIsReadIsNotHiddenByIt(isNote: Bool) async throws {
        try await withLibrary([("BSB", Self.john)]) { model, _, _ in
            let reader = await window(on: place("BSB", 1), model)
            reader.becomeActive(in: model)
            var reads = 0
            await ReaderWorkspace.$afterReadingChapter.withValue({
                reads += 1
                guard reads == 1 else { return }
                if isNote { try await write("Here", on: first, model) }
                else { try await highlight(first, in: "BSB", model) }
            }) {
                reader.refreshQuietly()
                await isRead(reader)
            }
            #expect(reads == 2)
            #expect(marks("BSB", model) == (isNote ? [0, 1] : [1, 0]))
        }
    }

    // MARK: A translation removed

    enum Removal: CaseIterable { case here, bySync, midSync }

    private func remove(_ id: String, _ removal: Removal, _ model: LibraryModel) async throws {
        let module = try #require(model.modules.first { $0.id == id })
        guard removal != .here else { return await model.remove(module).value }
        try await model.library.removeQueuingForSync(module)
        if removal == .bySync { await model.refresh(quiet: true).value }
    }

    @Test(.timeLimit(.minutes(5)), arguments: Removal.allCases)
    func theReaderMovesOffARemovedTranslationWhereItStands(removal: Removal) async throws {
        try await withLibrary([("BSB", Self.john), ("ESV", Self.john)], default: "ESV") { model, _, defaults in
            let reader = await window(on: place("ESV", 1), model)
            reader.becomeActive(in: model)
            reader.openHistoryLocation(place("ESV", 2))
            await isRead(reader)
            reader.focusVerse(43_002_001)
            try await remove("ESV", removal, model)
            // A sync still going has not had the library read again.
            if removal == .midSync { reader.refreshQuietly() }
            await isRead(reader)
            #expect(model.errorMessage == nil)
            #expect(reader.currentLocation == place("BSB", 2, verse: 43_002_001))
            #expect(reader.chapter?.translationID == "BSB")
            #expect(model.readerLocation == reader.currentLocation)
            #expect(defaults.string(forKey: "reader.defaultTranslationID") == "ESV")
            #expect(reader.recentLocations == [place("BSB", 1)])
            await model.refreshNow()
            await isRead(reader)
            #expect(model.errorMessage == nil)
            #expect(reader.currentLocation == place("BSB", 2, verse: 43_002_001))
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func windowsBehindAndTabsPutAwayMoveOffItToo() async throws {
        let root = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/LibraryRootView.swift"), encoding: .utf8)
        let change = try #require(root.components(separatedBy: ".onChange(of: model.translations.map(\\.id))").dropFirst().first)
        #expect(change.components(separatedBy: "\n        }")[0].contains("workspace.translationsChanged()"))

        try await withLibrary([("BSB", Self.john), ("ESV", Self.john)]) { model, _, _ in
            let front = await window(on: place("BSB", 1), model)
            front.becomeActive(in: model)
            let told = await window(on: place("ESV", 2), model), clicked = await window(on: place("ESV", 2), model)
            let pool = ReaderTabPool(), kept = pool.currentID, released = UUID()
            pool.current.start(model: model, at: place("ESV", 2))
            await isRead(pool.current)
            let second = pool.show(released).workspace
            second.start(model: model, at: place("ESV", 1))
            await isRead(second)
            second.openHistoryLocation(place("ESV", 2))
            await isRead(second)
            pool.show(kept)
            pool.releaseHidden()

            try await remove("ESV", .bySync, model)
            await isRead(front)
            @MainActor func check(_ reader: ReaderWorkspace, _ name: Comment) async {
                await isRead(reader)
                #expect(reader.currentLocation == place("BSB", 2), name)
                #expect(reader.chapter?.translationID == "BSB", name)
                #expect(model.errorMessage == nil, name)
            }
            told.translationsChanged()
            await check(told, "behind")
            #expect(model.readerLocation == front.currentLocation)
            clicked.becomeActive(in: model)
            await check(clicked, "come forward")
            #expect(model.readerLocation == clicked.currentLocation)
            pool.current.refreshQuietly()
            await check(pool.current, "kept")
            let (again, isNew) = pool.show(released)
            try #require(isNew)
            again.start(model: model, at: place("ESV", 2))
            await check(again, "released")
            #expect(again.recentLocations == [place("BSB", 1)])
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func itLandsWhereTheOtherTranslationHasNoSuchPlace() async throws {
        let more: Books = [("Matthew", 40, 1), ("John", 43, 3)]
        for (opening, landing) in [(place("ESV", 43, 3, verse: 43_003_001), place("BSB", 43, 2)),
                                   (place("ESV", 40, 1, verse: 40_001_001), place("BSB", 43, 1))] {
            try await withLibrary([("BSB", [("John", 43, 2)]), ("ESV", more)]) { model, _, _ in
                let reader = await window(on: opening, model)
                reader.becomeActive(in: model)
                reader.focusVerse(opening.verseReference)
                try await remove("ESV", .here, model)
                await isRead(reader)
                #expect(reader.currentLocation == landing)
                #expect(reader.missingBook == nil && model.errorMessage == nil)
                #expect(!reader.canGoBackInHistory)
            }
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func anOpenPlanStaysInItsReading(hasBook: Bool) async throws {
        let few: Books = [("Matthew", 40, 1)]
        try await withLibrary([("BSB", hasBook ? Self.john : few), ("ESV", few + Self.john)]) { model, _, _ in
            let readings = [40_001_001, 43_002_001].enumerated().map {
                LampPlanReading(id: $0, startReference: $1, endReference: $1)
            }
            var mode: PlanReadingMode? = PlanReadingMode(
                planID: "plan", planName: "Plan", day: 1, year: 2026, readings: readings, activeReadingID: 1)
            let plan = Binding(get: { mode }, set: { mode = $0 })
            let pool = ReaderTabPool()
            pool.claimFirst(for: pool.currentID, plan: plan)
            let reader = pool.current
            reader.start(model: model, at: place("ESV", 43, 2, verse: 43_002_001))
            reader.becomeActive(in: model)
            await isRead(reader)
            try await remove("ESV", .here, model)
            await isRead(reader)
            #expect(mode?.activeReadingID == 1)
            #expect(reader.currentLocation == place("BSB", 43, 2, verse: 43_002_001))
            #expect(reader.missingBook == (hasBook ? nil : 43))
            #expect(model.errorMessage == nil)
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func withNoTranslationLeftTheReaderIsEmptyAndKeepsItsPlace() async throws {
        try await withLibrary([("ESV", Self.john)]) { model, root, _ in
            let reader = await window(on: place("ESV", 2), model)
            reader.becomeActive(in: model)
            try await remove("ESV", .here, model)
            await isRead(reader)
            #expect(model.translations.isEmpty && model.selectedTranslationID == nil)
            #expect(reader.chapter == nil && !reader.isLoadingChapter && reader.missingBook == nil)
            #expect(model.errorMessage == nil)
            _ = try await model.library.install(from: ModuleMediaFixture.translation(id: "BSB", in: root, books: Self.john))
            await model.refreshNow()
            await isRead(reader)
            #expect(reader.currentLocation == place("BSB", 2) && reader.chapter?.number == 2)
        }
    }

    enum Kept: CaseIterable { case renamed, hidden, unreadable }

    @Test(.timeLimit(.minutes(5)), arguments: Kept.allCases)
    func aTranslationNotRemovedIsKept(_ why: Kept) async throws {
        let id = why == .renamed ? "KJVs" : "ESV"
        try await withLibrary([("BSB", Self.john), (id, Self.john)]) { model, root, _ in
            let front = await window(on: place("BSB", 1), model)
            front.becomeActive(in: model)
            let reader = await window(on: place(id, 2), model)
            switch why {
            case .renamed:
                _ = try await model.library.install(from: ModuleMediaFixture.translation(id: "KJV", in: root, books: Self.john))
                try await remove(id, .bySync, model)
            case .hidden:
                model.setModuleHidden(id, hidden: true)
                await model.refreshNow()
            case .unreadable:
                // The list passes over it, and its file is there.
                let file = try #require(model.library.installedDatabaseURL(moduleID: id))
                try Data("not a database".utf8).write(to: file)
                await model.refreshNow()
            }
            await isRead(front)
            #expect(model.translations.contains { $0.id == id } == false)
            reader.translationsChanged()
            reader.becomeActive(in: model)
            await isRead(reader)
            #expect(LampTranslationID.sameTranslation(try #require(reader.selectedTranslationID), id))
            #expect(reader.selectedChapterNumber == 2)
            guard why != .unreadable else { return }
            #expect(reader.chapter.map { LampTranslationID.sameTranslation($0.translationID, id) } == true)
            #expect(model.errorMessage == nil)
        }
    }
}
