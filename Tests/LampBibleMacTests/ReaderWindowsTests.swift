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
}
