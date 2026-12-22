import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

@MainActor
struct PersonalNoteDeletionTests {
    private let reference = 43_001_001
    private let personal = LampPersonalModule.notes.id
    private let footnote = LampVerseFootnote(id: "a", kind: nil, content: "Compare Genesis 1.")
    private let picture = LampMediaReference(id: "sun", type: .image, filename: "sun.png", mimeType: "image/png")

    private func withModel(_ check: (LibraryModel) async throws -> Void) async throws {
        let temporary = TemporaryDefaults("lamp.delete-note.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        try await check(model)
    }

    @Test func deletingRecordsTheDeletionAndClearsTheRowAndDraft() async throws {
        try await withModel { model in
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
            let draft = PersonalNoteDraft()
            draft.load(note, verse: 1)
            try #require(draft.saved.rangeEndVerse == 2 && draft.saved.mediaJSON == media)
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
            #expect(draft.current == .init(rangeEndVerse: 1))
            draft.revert()
            #expect(draft.current == .init(rangeEndVerse: 1))
        }
    }

    @Test func deleteIsOfferedForSavedNotesEvenWhileEditing() throws {
        let draft = PersonalNoteDraft()
        draft.load(nil, verse: 1)
        draft.current.content = "New"
        #expect(!draft.isSavedNote)
        draft.load(LampVerseNote(reference: reference, content: "Saved"), verse: 1)
        draft.current.content = ""
        #expect(draft.hasUnsavedEdits && draft.isSavedNote)
        let media = try LampPortableDevotionalMedia.appending(picture, to: nil)
        draft.load(LampVerseNote(reference: reference, content: "", mediaJSON: media), verse: 1)
        #expect(draft.isSavedNote)
        draft.load(LampVerseNote(reference: reference, content: "", footnotes: [footnote]), verse: 1)
        #expect(draft.isSavedNote)
        for flag in [\PersonalNoteDraft.isSaving, \.isLoading, \.isAttaching] {
            draft[keyPath: flag] = true
            #expect(!draft.canDelete)
            draft[keyPath: flag] = false
        }
        #expect(draft.canDelete)
    }

    @Test func cancellingKeepsTheDraftAndSavedNote() async throws {
        try await withModel { model in
            let note = try #require(try await model.library.setPersonalVerseNote(reference: reference, content: "Saved"))
            let draft = PersonalNoteDraft()
            draft.load(note, verse: 1)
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
        try await withModel { model in
            let module = try await model.library.createEditableModule(kind: .notes, name: "Study")
            let target = NoteTarget(module.id, in: model)
            let note = try #require(try await model.library.setPersonalVerseNote(
                reference: reference, moduleID: module.id, content: "Saved"))
            let draft = PersonalNoteDraft()
            draft.load(note, verse: 1)
            draft.current.content = "Still editing"
            try await model.library.deleteEditableModule(id: module.id)
            draft.requestDeletion()
            await NoteDeletion(reference: reference, target: target, draft: draft).confirm(in: model)?.value
            #expect(draft.current.content == "Still editing")
            #expect(draft.saved.content == "Saved")
            #expect(draft.errorMessage == target.message(for: LampLibraryError.moduleNotFound(module.id)))
            #expect(draft.canDelete)
        }
    }
}
