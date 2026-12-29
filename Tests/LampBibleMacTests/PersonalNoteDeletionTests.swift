import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct PersonalNoteDeletionTests {
    private let reference = 43_001_001
    private let personal = LampPersonalModule.notes.id
    private let footnote = LampVerseFootnote(id: "a", kind: nil, content: "Compare Genesis 1.")
    private let picture = LampMediaReference(id: "sun", type: .image, filename: "sun.png", mimeType: "image/png")

    private func withModel(_ check: (LibraryModel, StudyPaneState) async throws -> Void) async throws {
        let temporary = TemporaryDefaults("lamp.delete-note.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        try await check(model, StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults))
    }

    @Test func deletingRecordsTheDeletionAndClearsTheRowAndDraft() async throws {
        try await withModel { model, _ in
            let root = model.library.rootURL
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("sun.png")
            let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            try #require(Data(base64Encoded: png)).write(to: source)
            let destination = NoteMediaDestination(reference: reference, moduleID: personal)
            let file = try await destination.store(source, in: model.library)
            let media = try LampPortableDevotionalMedia.appending(
                LampMediaReference(id: "sun", type: .image, filename: file.lastPathComponent, mimeType: "image/png"),
                to: nil)
            try await model.savePersonalNote(reference: reference, title: "Light", content: "![Sun](\(file.lastPathComponent))",
                                             verseReferences: [reference, reference + 1], footnotes: [footnote],
                                             mediaJSON: media)
            let note = try #require(try await model.personalNote(for: reference))
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(note)
            try #require(draft.saved.verseReferences == [reference, reference + 1] && draft.saved.mediaJSON == media)
            try #require(draft.saved.footnotes.count == 1 && draft.saved.title == "Light")
            draft.current.content = "Unfinished"
            draft.seed = .init(reference: reference, text: "Light")
            draft.seededContent = "> Light"
            let original = draft.editorID
            draft.requestDeletion()
            let deletion = NoteDeletion(reference: reference, target: NoteTarget(personal, in: model), draft: draft)
            #expect(deletion.question == "Delete the note on \(LampBibleReferenceFormatter.describeRange(from: reference, to: reference))?")
            #expect(!deletion.question.contains(String(reference)))
            let work = try #require(deletion.confirm(in: model))
            #expect(OpenNoteEditors.verses.contains(reference))
            await work.value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(!model.hasPersonalNote(for: reference))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let ledger = try await model.library.personalDeletionLedger()
            #expect(ledger.entry(.note, note.id)?.deletedAt != nil)
            #expect(draft.editorID != original)
            #expect(draft.seed == nil && draft.seededContent.isEmpty)
            #expect(!draft.hasUnsavedEdits && !draft.isSavedNote)
            #expect(draft.current == .init(on: reference))
            draft.revert()
            #expect(draft.current == .init(on: reference))
        }
    }

    @Test func deleteIsOfferedForSavedNotesEvenWhileEditing() async throws {
        try await withModel { model, _ in try deleteIsOffered(in: model) }
    }

    private func deleteIsOffered(in model: LibraryModel) throws {
        let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
        draft.load(nil)
        draft.current.content = "New"
        #expect(!draft.isSavedNote)
        draft.load(LampVerseNote(reference: reference, content: "Saved"))
        draft.current.content = ""
        #expect(draft.hasUnsavedEdits && draft.isSavedNote)
        let media = try LampPortableDevotionalMedia.appending(picture, to: nil)
        draft.load(LampVerseNote(reference: reference, content: "", mediaJSON: media))
        #expect(draft.isSavedNote)
        draft.load(LampVerseNote(reference: reference, content: "", footnotes: [footnote]))
        #expect(draft.isSavedNote)
        for flag in [\PersonalNoteDraft.isSaving, \.isLoading, \.isAttaching] {
            draft[keyPath: flag] = true
            #expect(!draft.canDelete)
            draft[keyPath: flag] = false
        }
        #expect(draft.canDelete)
    }

    @Test func cancellingKeepsTheDraftAndSavedNote() async throws {
        try await withModel { model, _ in
            let note = try #require(try await model.library.setPersonalVerseNote(reference: reference, content: "Saved"))
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(note)
            draft.current.content = "Still editing"
            let before = draft.current
            draft.requestDeletion()
            #expect(draft.confirmingDeletion)
            draft.cancelDeletion()
            #expect(!draft.confirmingDeletion)
            #expect(draft.current == before)
            #expect(draft.saved.content == "Saved")
            #expect(try await model.personalNote(for: reference) == note)
        }
    }

    @Test func failureKeepsEditsAndReportsTheError() async throws {
        try await withModel { model, _ in
            let module = try await model.library.createEditableModule(kind: .notes, name: "Study")
            let target = NoteTarget(module.id, in: model)
            let note = try #require(try await model.library.setPersonalVerseNote(
                reference: reference, moduleID: module.id, content: "Saved"))
            let draft = PersonalNoteDraft(reference: reference, target: target)
            draft.load(note)
            draft.current.content = "Still editing"
            try await model.library.deleteEditableModule(id: module.id)
            draft.requestDeletion()
            await NoteDeletion(reference: reference, target: target, draft: draft).confirm(in: model)?.value
            #expect(draft.current.content == "Still editing")
            #expect(draft.saved.content == "Saved")
            #expect(draft.errorMessage == target.message(for: LampLibraryError.moduleNotFound(module.id)))
            #expect(model.errorMessage == nil)
            #expect(draft.canDelete)
        }
    }

    @Test func deletingSaysWhenAnotherTabsDraftLosesItsPictures() async throws {
        try await withModel { model, pane in
            try await saveNote(in: model, at: reference)
            let other = StudyPaneState()
            let draft = other.openNoteDraft(on: reference, in: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            let menu = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            @MainActor func warns(_ menu: ReaderNoteMenu) throws -> Bool {
                try #require(menu.deletion(for: reference)).explanation.contains("another tab or window will lose their pictures")
            }
            draft.current.content = "Typed"
            #expect(try !warns(menu))
            draft.current.mediaJSON = #"[{"id":"dawn"}]"#
            #expect(try warns(menu))
            // Its own pane says it takes the unsaved words, which is the whole of what is lost.
            #expect(try !warns(ReaderNoteMenu(studyPane: other, model: model) { _ in }))
            draft.revert()
            #expect(try !warns(menu))
            draft.isAttaching = true
            #expect(try warns(menu))
        }
    }

    @Test func readerReportsFailureAboveChatAndKeepsTheDraft() async throws {
        try await withModel { model, pane in
            try await model.createEditableModule(kind: .notes, name: "Study")
            let module = try #require(model.editableNoteModules.first)
            try await saveNote(in: model, at: reference, moduleID: module.id)
            pane.chooseNoteModule(module.id, in: model)
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(module.id, in: model))
            draft.load(try await model.personalNote(for: reference, moduleID: module.id))
            draft.current.content = "Still editing"
            pane.column = .chat
            let menu = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            let deletion = try #require(menu.deletion(for: reference))
            try #require(deletion.draft === draft)
            try await model.library.deleteEditableModule(id: module.id)
            await deletion.confirm(in: model)?.value
            #expect(model.errorMessage == deletion.target.message(for: LampLibraryError.moduleNotFound(module.id)))
            #expect(draft.errorMessage == nil)
            #expect(draft.current.content == "Still editing" && draft.saved.content == "Light")
        }
    }

    private func saveNote(
        in model: LibraryModel, at verse: Int, moduleID: String = LampPersonalModule.notes.id
    ) async throws {
        try await model.savePersonalNote(reference: verse, moduleID: moduleID, title: nil, content: "Light",
                                         verseReferences: [verse], footnotes: [])
    }

    @Test func readerMatchesBothTheVerseAndTheChosenModule() async throws {
        try await withModel { model, pane in
            try await model.createEditableModule(kind: .notes, name: "Study")
            let module = try #require(model.editableNoteModules.first)
            try await saveNote(in: model, at: reference)
            try await saveNote(in: model, at: reference, moduleID: module.id)
            try await saveNote(in: model, at: reference + 1, moduleID: module.id)
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(module.id, in: model))
            draft.load(try await model.personalNote(for: reference, moduleID: module.id))
            var requests: [NoteDeletion] = []
            let menu = ReaderNoteMenu(studyPane: pane, model: model) { requests.append($0) }
            pane.chooseNoteModule(module.id, in: model)
            menu.requestDeletion(reference)
            menu.requestDeletion(reference + 1)
            pane.chooseNoteModule(personal, in: model)
            menu.requestDeletion(reference)
            try #require(requests.count == 3)
            #expect(requests.map(\.reference) == [reference, reference + 1, reference])
            #expect(requests.map { $0.target.id } == [module.id, module.id, personal])
            #expect(requests[0].draft === draft)
            #expect(requests[1].draft == nil)
            #expect(requests[2].draft == nil)
        }
    }

    @Test func theReaderMenuSeesAKeptDraft() async throws {
        try await withModel { model, pane in
            try await saveNote(in: model, at: reference)
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            let menu = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            #expect(try #require(menu.deletion(for: reference)).takesUnsavedWords == false)
            draft.current.content = "Typed"
            pane.closeNoteDraft(draft)
            let deletion = try #require(menu.deletion(for: reference))
            #expect(deletion.draft === draft)
            #expect(deletion.explanation.contains("words you haven’t saved"))
            // A picture on its way still protects the note, with no editor showing it.
            draft.isAttaching = true
            #expect(!deletion.isEnabled)
            draft.isAttaching = false
            await deletion.confirm(in: model)?.value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(pane.noteDraft(on: reference, in: personal) == nil && pane.unsavedNotes.isEmpty)
        }
    }

    private func highlighter(
        _ notes: ReaderNoteMenu, open: @escaping (Int, String?) -> Void = { _, _ in }
    ) -> ReaderHighlighter {
        let highlighter = ReaderHighlighter()
        highlighter.actions = .init(
            highlights: { _ in [] }, translation: { nil }, verseLength: { _ in 5 },
            save: { _, _, _, _, _ in }, restyle: { _, _, _ in }, delete: { _ in },
            openNote: open, notes: notes, copy: { _, _ in }, moreOptions: { _ in }, failed: { _ in })
        return highlighter
    }

    @Test func readerPresentsEvenWhenChatDisablesTheMountedEditor() async throws {
        try await withModel { model, pane in
            try await saveNote(in: model, at: reference)
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            draft.current.content = "Unsaved"
            pane.column = .chat
            try #require(!pane.isStudyOnScreen)
            var presented: NoteDeletion?
            let reader = TranslationReaderView(
                model: model, workspace: ReaderWorkspace(), isShown: true, planReadingMode: .constant(nil),
                readerSidebar: .constant(.chat), lexicalHoverStore: ReaderLexicalHoverStore(),
                isSidebarTransitioning: false, showImporter: {})
            reader.highlighter.actions = reader.highlighterActions(
                studyPane: pane, noteDeletion: Binding(get: { presented }, set: { presented = $0 }))
            defer { reader.highlighter.actions = nil }
            let verse = LampVerse(id: reference, number: 1, text: "Light", beginsParagraph: true)
            let row = ReaderNativeContextMenuAugmenter.Coordinator(entries: reader.verseContextMenuEntries(verse))
            let menu = NSMenu()
            row.augment(menu: menu)
            let index = menu.indexOfItem(withTitle: "Delete Note…")
            try #require(index >= 0)
            menu.performActionForItem(at: index)
            #expect(!draft.confirmingDeletion)
            let deletion = try #require(presented)
            try #require(deletion.draft === draft)
            let work = try #require(deletion.confirm(in: model))
            await work.value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(draft.current == .init(on: reference))
        }
    }

    @Test func readerProtectsAnUnsavedPictureWhenANoteArrives() async throws {
        try await withModel { model, pane in
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(personal, in: model))
            let destination = draft.destination
            draft.load(nil)
            try await saveNote(in: model, at: reference)
            let notes = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            let deletion = try #require(notes.deletion(for: reference))
            try #require(deletion.isEnabled)

            let source = model.library.rootURL.appendingPathComponent("sun.png")
            try Data("sunrise".utf8).write(to: source)
            let stored = try await destination.store(source, in: model.library)
            draft.current.mediaJSON = try LampPortableDevotionalMedia.appending(
                LampMediaReference(type: .image, filename: stored.lastPathComponent, mimeType: "image/png"), to: nil)
            let row = ReaderNativeContextMenuAugmenter.Coordinator(entries: [.verseNotes(reference, highlighter(notes))])
            let menu = NSMenu()
            row.augment(menu: menu)
            #expect(menu.item(withTitle: "Delete Note…")?.isEnabled == false)
            let work = deletion.confirm(in: model)
            #expect(work == nil)
            await work?.value
            #expect(FileManager.default.fileExists(atPath: stored.path))
            #expect(try await model.personalNote(for: reference) != nil)

            // Deleting the note the editor shows takes its whole draft, new picture and all.
            let media = draft.current.mediaJSON
            draft.load(try await model.personalNote(for: reference))
            draft.current.mediaJSON = media
            #expect(draft.canDelete && deletion.isEnabled)
        }
    }

    @Test func menuChecksTheLiveEditorWhenOpenedAndKeepsNewTextAfterSync() async throws {
        try await withModel { model, pane in
            let draft = pane.openNoteDraft(on: reference, in: NoteTarget(personal, in: model))
            draft.load(nil)
            draft.current.content = "Still writing"
            var presented: NoteDeletion?
            let notes = ReaderNoteMenu(studyPane: pane, model: model) { presented = $0 }
            let row = ReaderNativeContextMenuAugmenter.Coordinator(entries: [.verseNotes(reference, highlighter(notes))])
            let menu = NSMenu()
            row.augment(menu: menu)
            #expect(menu.item(withTitle: "Delete Note…") == nil)
            try await saveNote(in: model, at: reference)
            for flag in [\PersonalNoteDraft.isLoading, \.isSaving, \.isAttaching] {
                draft[keyPath: flag] = true
                row.augment(menu: menu)
                #expect(menu.item(withTitle: "Delete Note…")?.isEnabled == false)
                draft[keyPath: flag] = false
            }
            row.augment(menu: menu)
            let item = try #require(menu.item(withTitle: "Delete Note…"))
            try #require(item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
            let deletion = try #require(presented)
            let work = try #require(deletion.confirm(in: model))
            await work.value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(draft.current.content == "Still writing" && draft.hasUnsavedEdits)
        }
    }

    @Test func confirmRechecksEveryBusyState() async throws {
        try await withModel { model, _ in
            for flag in [\PersonalNoteDraft.isLoading, \.isSaving, \.isAttaching] {
                try await saveNote(in: model, at: reference)
                let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
                draft.load(try await model.personalNote(for: reference))
                let deletion = NoteDeletion(reference: reference, target: NoteTarget(personal, in: model), draft: draft)
                try #require(deletion.isEnabled)
                draft[keyPath: flag] = true
                let work = deletion.confirm(in: model)
                #expect(work == nil)
                await work?.value
            }
        }
    }

    @Test(arguments: [false, true])
    func theReadersQuestionIsAboutTheNoteAskedOf(inAModule: Bool) async throws {
        try await withModel { model, pane in
            var id = personal
            if inAModule {
                try await model.createEditableModule(kind: .notes, name: "Study")
                id = try #require(model.editableNoteModules.first).id
                pane.chooseNoteModule(id, in: model)
            }
            try await saveNote(in: model, at: reference, moduleID: id)
            let menu = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            let asked = try #require(menu.deletion(for: reference))
            try await model.library.setPersonalVerseNote(reference: reference, moduleID: id, content: "From elsewhere")
            await asked.confirm(in: model)?.value
            #expect(try await model.personalNote(for: reference, moduleID: id)?.content == "From elsewhere")
            #expect(model.errorMessage?.contains("was changed elsewhere, so it was not deleted.") == true)
            // Asked again, it is about that one.
            await (try #require(menu.deletion(for: reference))).confirm(in: model)?.value
            #expect(try await model.personalNote(for: reference, moduleID: id) == nil)
        }
    }

    @Test func aNoteOnlyDatedAgainIsDeleted() async throws {
        try await withModel { model, _ in
            try await saveNote(in: model, at: reference)
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            draft.requestDeletion()
            try await model.library.setPersonalVerseNote(reference: reference, content: "Light")
            await NoteDeletion(reference: reference, target: draft.target, draft: draft).confirm(in: model)?.value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(draft.errorMessage == nil && !draft.isSavedNote)
        }
    }

    @Test func oldPageCannotWriteIntoTheEmptiedEditor() async throws {
        try await withModel { model, _ in
            try await saveNote(in: model, at: reference)
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            let oldPage = draft.editorContent(for: draft.editorID)
            oldPage.wrappedValue = "Before"
            try #require(draft.current.content == "Before")
            let deletion = NoteDeletion(reference: reference, target: NoteTarget(personal, in: model), draft: draft)
            let work = try #require(deletion.confirm(in: model))
            await work.value
            oldPage.wrappedValue = "Late edit"
            #expect(draft.current.content.isEmpty)
            draft.editorContent(for: draft.editorID).wrappedValue = "New page"
            #expect(draft.current.content == "New page")
        }
    }

    @Test func typingWhileSavingClearedTextStaysOnTheSamePageAndIsUnsaved() async throws {
        try await withModel { model, pane in
            try await saveNote(in: model, at: reference)
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            let page = draft.editorID
            draft.current.content = ""
            draft.current.verseReferences = [reference, reference + 1]
            let work = draft.submit(studyPane: pane, model: model)
            draft.current.content = "Still typing"
            await work.value
            #expect(draft.editorID == page)
            #expect(draft.current.content == "Still typing")
            #expect(draft.hasUnsavedEdits)
            #expect(draft.rangeEndVerse == 1)
            #expect(draft.saved == .init(on: reference))
        }
    }

    @Test func savingClearedTextAlsoClearsTheRangeAndMedia() async throws {
        try await withModel { model, pane in
            let media = try LampPortableDevotionalMedia.appending(picture, to: nil)
            try await model.savePersonalNote(reference: reference, title: nil, content: "![Sun](sun.png)",
                                             verseReferences: [reference, reference + 1], footnotes: [], mediaJSON: media)
            let draft = PersonalNoteDraft(reference: reference, target: NoteTarget(personal, in: model))
            draft.load(try await model.personalNote(for: reference))
            try #require(draft.rangeEndVerse == 2 && draft.current.mediaJSON == media)
            draft.current.content = ""
            await draft.submit(studyPane: pane, model: model).value
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(draft.rangeEndVerse == 1)
            #expect(draft.current.mediaJSON == nil)
            draft.revert()
            #expect(draft.current == .init(on: reference))
        }
    }

    @Test func noteItemsAppearOnceWithOrWithoutASelectionOrRowFallback() async throws {
        try await withModel { model, pane in
            var quote: String?
            let notes = ReaderNoteMenu(studyPane: pane, model: model) { _ in }
            let highlighter = highlighter(notes) { _, words in quote = words }
            let row = ReaderNativeContextMenuAugmenter.Coordinator(entries: [.verseNotes(reference, highlighter)])
            let text = NSTextView()
            text.textStorage?.setAttributedString(NSAttributedString(string: "Light", attributes: [
                ReaderTextMarks.verse: NSNumber(value: reference), ReaderHighlightMarks.offset: NSNumber(value: 0)
            ]))
            @MainActor func wordsMenu() -> NSMenu {
                let menu = NSMenu()
                for item in highlighter.menuItems(in: text, selection: NSRange(location: 0, length: 3), at: 1) {
                    menu.addItem(item)
                }
                return menu
            }
            let newNote = wordsMenu()
            row.augment(menu: newNote)
            #expect(newNote.items.filter { $0.title == "Add Note" }.count == 1)
            #expect(newNote.item(withTitle: "Delete Note…") == nil)
            let add = try #require(newNote.item(withTitle: "Add Note"))
            newNote.performActionForItem(at: newNote.index(of: add))
            #expect(quote == "Lig")

            try await saveNote(in: model, at: reference)
            // Paragraphs get the text menu alone. Both verse layouts add a row menu,
            // which also serves clicks off the text where the highlighter has no target.
            let paragraph = wordsMenu()
            let verse = wordsMenu()
            row.augment(menu: verse)
            let margin = NSMenu()
            row.augment(menu: margin)
            for menu in [paragraph, verse, margin] {
                #expect(menu.items.filter { $0.title == "Edit Note" }.count == 1)
                #expect(menu.items.filter { $0.title == "Delete Note…" }.count == 1)
            }
        }
    }
}
