import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct NotesAndHighlightsViewTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var library: LampLibrary { LampLibrary(rootURL: root.appendingPathComponent("Library")) }
    private let john = 43_001_001

    @Test func aNoteOpensItsModuleAndUncoversNotesInThisTab() async throws {
        let defaults = TemporaryDefaults("lamp.notes-and-highlights.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = self.library
        _ = try await library.install(from: ModuleMediaFixture.translation(id: "T", in: root))
        _ = try await library.createEditableModule(kind: .notes, name: "Study", id: "study")
        try await library.setPersonalVerseNote(reference: john, moduleID: "study", content: "Opening")
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let reader = ReaderWorkspace()
        reader.startBlank(model: model)
        let pane = StudyPaneState(defaults: defaults.defaults)
        pane.column = .chat
        var selection = LibrarySection.notesAndHighlights
        let page = try await library.notesAndHighlights()
        let note = try #require(page.items.first)
        note.open(in: reader, pane: pane, model: model) { selection = $0 }
        #expect(selection == .reader)
        #expect(reader.currentLocation == ReaderLocation(
            translationID: "T", bookNumber: 43, chapterNumber: 1, verseReference: john))
        #expect(pane.column == .study && pane.tool == "notes")
        #expect(pane.noteTarget?.id == "study")
        #expect(model.preferredNoteModuleID == LampPersonalModule.notes.id)

        let editing = StudyPaneState(defaults: defaults.defaults)
        editing.chooseNoteModule(LampPersonalModule.notes.id, in: model)
        let typed = editing.typeNote("Typed", at: john + 1, in: model)
        note.open(in: reader, pane: editing, model: model) { selection = $0 }
        #expect(editing.noteTarget?.id == "study")
        #expect(editing.noteDraft(on: john + 1, in: LampPersonalModule.notes.id) === typed && typed.hasUnsavedEdits)
        #expect(editing.column == .study && editing.tool == "notes")
    }

    @Test func aHighlightOpensItsTranslationWithoutChangingTheTool() async throws {
        let defaults = TemporaryDefaults("lamp.notes-and-highlights.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = self.library
        _ = try await library.install(from: ModuleMediaFixture.translation(id: "T", in: root))
        try await library.saveVerseHighlight(translationID: "T", reference: john, startOffset: 7, endOffset: 16)
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let reader = ReaderWorkspace()
        reader.openReference(1_001_001, translationID: "A")
        let pane = StudyPaneState(defaults: defaults.defaults)
        pane.tool = "verse"
        var selection = LibrarySection.notesAndHighlights
        let page = try await library.notesAndHighlights()
        let mark = try #require(page.items.first)
        #expect(mark.excerpt == "beginning")
        mark.open(in: reader, pane: pane, model: model) { selection = $0 }
        #expect(selection == .reader)
        #expect(reader.currentLocation == ReaderLocation(
            translationID: "T", bookNumber: 43, chapterNumber: 1, verseReference: john))
        #expect(pane.column == nil && pane.tool == "verse")
    }

    /// With nothing to list, the filters stay at the top of the page.
    @Test(arguments: [false, true])
    func theFiltersStayAtTheTopOfAnEmptyPage(filtered: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let list = NotesAndHighlightsList(debounce: {})
        if filtered { list.query.kind = .note }
        await list.load(from: library)
        #expect(list.items?.isEmpty == true)
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 800, height: 700),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: NotesAndHighlightsContent(list: list, open: { _ in }))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let search = try #require(field(in: host))
        let frame = search.convert(search.bounds, to: host)
        #expect((host.isFlipped ? frame.minY : 700 - frame.maxY) < 120)
    }

    private func fiveNotes() async throws -> LampLibrary {
        let library = self.library
        for offset in 0..<5 {
            try await library.setPersonalVerseNote(reference: john + offset, content: "Line \(offset)")
        }
        return library
    }

    @Test func reachingTheEndAppendsOnePageAtATime() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await fiveNotes()
        let list = NotesAndHighlightsList(limit: 2)
        #expect(list.query.order == .canonical && list.query.kind == nil)
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == [john, john + 1])
        let first = try #require(list.next)
        let request = list.request
        list.reachedEnd(at: first)
        list.reachedEnd(at: first)
        #expect(list.request == request + 1)
        #expect(list.items?.count == 2)
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == [john, john + 1, john + 2, john + 3])
        list.reachedEnd(at: try #require(list.next))
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == Array(john...john + 4))
        #expect(list.next == nil)
    }

    @Test func filtersOrderAndSearchRestartAtTheFirstPage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await fiveNotes()
        var waits = 0
        let list = NotesAndHighlightsList(limit: 2, debounce: { waits += 1 })
        await list.load(from: library)
        list.reachedEnd(at: try #require(list.next))
        await list.load(from: library)
        list.query.kind = .note
        #expect(list.items?.count == 4 && list.next == nil)
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == [john, john + 1])
        list.reachedEnd(at: try #require(list.next))
        list.query.order = .dateChanged
        #expect(list.items?.count == 2 && list.next == nil)
        await list.load(from: library)
        #expect(waits == 0)
        list.query.text = "Line 4"
        #expect(list.items?.count == 2)
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == [john + 4])
        list.query.text = "no match"
        await list.load(from: library)
        #expect(waits == 2)
        #expect(list.items?.isEmpty == true && list.failure == nil)
    }

    @Test func quietRefreshSignalsOnlyChangedNotesAndHighlights() async throws {
        let defaults = TemporaryDefaults("lamp.notes-and-highlights.")
        defer {
            defaults.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = self.library
        let model = LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        var changes = 0
        let subscription = model.notesAndHighlightsChanged.sink { changes += 1 }
        defer { subscription.cancel() }
        await model.refresh(quiet: true).value
        #expect(changes == 0)
        try await library.setPersonalVerseNote(reference: john, content: "Opening")
        await model.refresh(quiet: true).value
        #expect(changes == 1)
        let mark = try await library.saveVerseHighlight(translationID: "T", reference: john, startOffset: 1, endOffset: 3)
        await model.refresh(quiet: true).value
        #expect(changes == 2)
        try await model.savePersonalNote(reference: john, title: nil, content: "Edited", verseReferences: [], footnotes: [])
        #expect(changes == 3)
        await model.refresh(quiet: true).value
        #expect(changes == 3)
        try await library.deleteVerseHighlight(id: mark.id)
        await model.refresh(quiet: true).value
        #expect(changes == 4)
        let archive = root.appendingPathComponent("study.lamp")
        try LampPersonalNotesFile.archive(
            [LampVerseNote(id: "study:43001001", moduleID: "study", reference: john, content: "Printed")],
            moduleID: "study", name: "Study"
        ).write(to: archive)
        _ = try await library.install(from: archive)
        await model.refresh(quiet: true).value
        #expect(changes == 5)
        await model.refreshNow()
        #expect(changes == 5)
    }

    @Test func appendSkipsRepeatedIDsAndAdvancesTheCursor() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await fiveNotes()
        let list = NotesAndHighlightsList(limit: 2)
        await list.load(from: library)
        let cursor = try #require(list.next)
        list.reachedEnd(at: cursor)
        await list.load { query, _, _ in try await library.notesAndHighlights(query, limit: 3) }
        #expect(list.items?.map(\.reference) == [john, john + 1, john + 2])
        #expect(list.next != nil && list.next != cursor)
    }

    @Test func refreshReadsAtMostFiveHundredShownRowsPerCall() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("study.lamp")
        let notes = (0..<501).map { offset in
            LampVerseNote(id: "study:\(john + offset)", moduleID: "study", reference: john + offset, content: "Line")
        }
        try LampPersonalNotesFile.archive(notes, moduleID: "study", name: "Study").write(to: archive)
        let library = self.library
        _ = try await library.install(from: archive)
        let list = NotesAndHighlightsList()
        await list.load(from: library)
        while let next = list.next {
            list.reachedEnd(at: next)
            await list.load(from: library)
        }
        try #require(list.items?.count == 501)
        list.reload()
        var limits: [Int] = []
        await list.load { query, cursor, limit in
            limits.append(limit)
            return try await library.notesAndHighlights(query, after: cursor, limit: limit)
        }
        #expect(limits == [500, 1])
        #expect(list.items?.count == 501 && list.next == nil)
    }

    @Test func refreshRebuildsTheLoadedPagesFromFreshCursors() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await fiveNotes()
        let list = NotesAndHighlightsList(limit: 2)
        await list.load(from: library)
        list.reachedEnd(at: try #require(list.next))
        await list.load(from: library)
        try await library.setPersonalVerseNote(reference: 1_001_001, content: "Earlier")
        list.reload()
        #expect(list.items?.count == 4 && list.next == nil)
        await list.load(from: library)
        #expect(list.items?.map(\.reference) == [1_001_001, john, john + 1, john + 2])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_NOTES_CAPTURE"] != nil))
    func notesAndHighlightsDrawOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_NOTES_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = self.library
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func install(_ id: String, _ json: String) async throws {
            let url = root.appendingPathComponent("\(id).lamp")
            _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "\(id).json", destinationURL: url)
            _ = try await library.install(from: url)
        }
        try await install("T", #"""
        {"meta":{"schemaVersion":"1.0","id":"T","type":"translation","name":"Text","abbreviation":"T","language":"en","versification":"eng"},
         "books":[{"id":"John","name":"John","number":43,"testament":"NT","chapters":[{"chapter":1,"verses":[
           {"v":1,"content":{"text":"In the beginning was the Word, and the Word was with God."}},
           {"v":2,"content":{"text":"The same was in the beginning with God."}},
           {"v":3,"content":{"text":"All things were made by him."}},
           {"v":4,"content":{"text":"In him was life; and the life was the light of men."}},
           {"v":5,"content":{"text":"And the light shineth in darkness."}}]}]}]}
        """#)
        let colors = [LampHighlightPalette.yellow, LampHighlightPalette.green, LampHighlightPalette.blue, LampHighlightPalette.pink]
        let marks = zip([0, 2, 3, 4], colors).map { offset, entry -> String in
            let length = [16, 0, 27, 15, 33][offset]
            return #"{"ref":\#(john + offset),"highlights":[{"sc":0,"ec":\#(length),"style":0,"color":"\#(entry.hex)"}]}"#
        }
        try await install("Themes", #"""
        {"meta":{"schemaVersion":"1.0","id":"Themes","type":"highlights","name":"Themes in John","translationId":"T","lastModified":1767272400},
        "verses":[\#(marks.joined(separator: ","))]}
        """#)
        for (offset, text) in [
            (0, "John opens with the same words as Genesis. What does he want us to hear in that echo?"),
            (1, "Read these lines together. The Word is already present before anything is made."),
            (4, "Trace the image of light through the rest of the chapter."),
            (5, "John introduces a witness.")
        ] {
            let ref = john + offset
            try await library.saveVerseNote(.init(
                id: LampLibrary.noteID(moduleID: LampPersonalModule.notes.id, reference: ref),
                reference: ref, content: text, verseReferences: offset == 1 ? [john + 2] : [],
                lastModified: Date(timeIntervalSince1970: 1_767_186_000)
            ), preserveLastModified: true)
        }
        let list = NotesAndHighlightsList(limit: 4)
        await list.load(from: library)
        list.reachedEnd(at: try #require(list.next))
        await list.load(from: library)
        try #require(list.next == nil)
        let items = try #require(list.items)
        try #require(items.count == 8 && items.allSatisfy { !$0.excerpt.isEmpty })
        #expect(items.compactMap(\.color) == colors.map(\.hex))
        for dark in [false, true] {
            try await EditableModuleListsTests().capture(
                NotesAndHighlightsContent(list: list, open: { _ in }),
                size: CGSize(width: 760, height: 740), dark: dark,
                to: output.appendingPathComponent(dark ? "notes-dark.png" : "notes.png"))
        }
    }
}
