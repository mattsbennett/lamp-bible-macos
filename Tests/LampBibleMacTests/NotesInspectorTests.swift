import AppKit
import LampBibleMacSupport
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor @Suite(.serialized)
struct NotesInspectorTests {
    private let six = 62_004_006, seven = 62_004_007, eight = 62_004_008

    @Observable final class Reloads {
        var token = UUID()
    }

    private struct ReloadingEditor: View {
        let reloads: Reloads
        let verse: LampVerse
        let target: NoteTarget

        var body: some View {
            PersonalNoteEditor(reference: verse.id, verse: verse, target: target, editableNotes: [],
                               hasPersonalNote: true, installedNotes: [], reloadToken: reloads.token)
        }
    }

    private func withPane(
        editorOnly: Bool = false,
        _ check: (NSView, ReaderWorkspace, StudyPaneState, Reloads) async throws -> Void
    ) async throws {
        let temporary = TemporaryDefaults("lamp.notes-inspector.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let defaults = temporary.defaults
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: defaults,
                                 agentApplicationSupportURL: nil)
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        let link = ReaderScrollLink(defaults: defaults)
        let verses = (1...21).map {
            LampVerse(id: 62_004_000 + $0, number: $0, text: "Words \($0)", beginsParagraph: true)
        }
        let reader = ReaderWorkspace(contents: ReaderChapterContents(chapter: LampChapter(translationID: "T",
            book: LampTranslationBook(id: 62, osisID: "1John", name: "1 John", testament: "NT", chapterCount: 5),
            number: 4, verses: verses, headings: [])))
        for verse in [six, seven] {
            try await model.savePersonalNote(reference: verse, title: "Note \(verse % 1000)",
                                             content: "Body \(verse % 1000)", verseReferences: [verse], footnotes: [])
        }

        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 440, height: 760),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        if editorOnly { reader.focusVerse(six) }
        let reloads = Reloads()
        let view = editorOnly
            ? AnyView(ReloadingEditor(reloads: reloads, verse: verses[5], target: pane.target(in: model)))
            : AnyView(NotesInspectorView())
        let host = NSHostingView(rootView: view.environmentObject(model).environmentObject(reader)
            .environmentObject(link).environment(pane).defaultAppStorage(defaults))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        try await check(host, reader, pane, reloads)
    }

    // Bound a broken view by work. A passing one advances as soon as it reports the change.
    private func wait(_ host: NSView, until ready: () -> Bool) async {
        for _ in 0..<1_000 {
            host.layoutSubtreeIfNeeded()
            if ready() { return }
            await Task.yield()
        }
    }

    private func titles(in view: NSView) -> [String] {
        if let field = view as? NSTextField, field.stringValue.hasPrefix("Note "), !field.visibleRect.isEmpty {
            return [field.stringValue]
        }
        return view.subviews.flatMap { titles(in: $0) }
    }

    @Test func theSelectedVerseShowsItsOwnEditor() async throws {
        try await withPane { host, reader, pane, _ in
            for verse in [six, seven, six, seven, eight, six, seven, six] {
                reader.focusVerse(verse)
                let expected = verse == eight ? [] : ["Note \(verse % 1000)"]
                await wait(host) {
                    titles(in: host) == expected && pane.noteDraft?.destination?.reference == (verse == eight ? nil : verse)
                }
                #expect(titles(in: host) == expected, "Selected \(verse)")
            }
        }
    }

    @Test func onlyTheShownVerseIsHeld() async throws {
        try await withPane { host, reader, pane, _ in
            for verse in [six, seven, eight, six] {
                reader.focusVerse(verse)
                let expected: Set<Int> = verse == eight ? [] : [verse]
                @MainActor func held() -> Set<Int> { OpenNoteEditors.verses.intersection([six, seven, eight]) }
                await wait(host) {
                    held() == expected && (verse == eight ? pane.noteDraft == nil : pane.noteDraft?.isLoading == false)
                }
                #expect(held() == expected, "Selected \(verse)")
            }
        }
    }

    @Test func returningToAnEditorWhoseLoadFinishedAwayShowsTheNote() async throws {
        try await withPane(editorOnly: true) { host, reader, pane, _ in
            // Keep this editor mounted. Move before the library read can return to the main actor.
            let draft = try #require(pane.noteDraft)
            try #require(draft.isLoading)
            reader.focusVerse(seven)
            await wait(host) { !draft.isLoading }
            reader.focusVerse(six)
            host.layoutSubtreeIfNeeded()
            #expect(pane.noteDraft === draft)
            #expect(!draft.isLoading)
            #expect(draft.current.title == "Note 6")
        }
    }

    @Test func aReplacedLoadLeavesTheEditorWaitingForTheNewOne() async throws {
        try await withPane(editorOnly: true) { host, _, pane, reloads in
            let draft = try #require(pane.noteDraft)
            try #require(draft.isLoading)
            reloads.token = UUID()
            // The first moment the editor takes typing must be after the last load.
            await wait(host) { !draft.isLoading }
            #expect(!draft.isLoading)
            #expect(draft.current.title == "Note 6")
        }
    }
}
