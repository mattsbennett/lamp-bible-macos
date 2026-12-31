import AppKit
import Combine
import class GRDB.DatabaseQueue
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

@Suite(.withoutOthersChats)
@MainActor
struct EditableModuleListsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let reference = 43_001_001
    private let content = "Light shines in the darkness."

    private func withLibrary(
        personal: Bool = false,
        _ check: (LibraryModel, UserDefaults, LampEditableModule, LampEditableModule) async throws -> Void
    ) async throws {
        let temporary = TemporaryDefaults("lamp.editable.")
        let defaults = temporary.defaults
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(true, forKey: AIFeatures.key)
        defaults.set(personal, forKey: "agent.moduleAccess.personal")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let writing = try await library.createEditableModule(
            kind: .devotional, name: "Reflections on the Gospel of John")
        let notes = try await library.createEditableModule(kind: .notes, name: "Gospel Study")
        _ = try await library.setPersonalVerseNote(reference: reference, moduleID: notes.id, content: content)
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        try await check(model, defaults, notes, writing)
    }

    @Test func theModelListsEditableModulesAfterARead() async throws {
        try await withLibrary { model, _, notes, writing in
            var changes: [[LampEditableModule]] = []
            let subscription = model.$editableModules.dropFirst().sink { changes.append($0) }
            defer { subscription.cancel() }
            await model.refreshNow()
            #expect(model.editableModules == [notes, writing])
            #expect(model.editableNoteModules == [notes])
            #expect(model.editableWritingModules == [writing])
            await model.refreshNow()
            #expect(changes == [[notes, writing]])
        }
    }

    @Test func installedModulesLoadWhenTheUserDatabaseCannotOpen() async throws {
        let temporary = TemporaryDefaults("lamp.editable.")
        let defaults = temporary.defaults
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(true, forKey: AIFeatures.key)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let url = try ModuleMediaFixture.translation(id: "ONE", in: root)
        _ = try await library.install(from: url)
        try FileManager.default.createDirectory(
            at: library.rootURL.appendingPathComponent("UserData.sqlite"), withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await library.editableModules() }

        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        #expect(model.modules.map(\.id) == ["ONE"])
        // An enabled-modules policy is published only once modules have loaded.
        let policy = try LampAgentAccessPolicyFile.read(from: model.agentAccessPolicyURL)
        #expect(policy == LampAgentAccessPolicy(allowedModuleIDs: ["ONE"], includesPersonalContent: false))
    }

    @Test func anInstallHeldEditableIsListedOnce() {
        let notes = LampInstalledModule(id: "Café", kind: .notes, name: "Notes")
        let writing = LampInstalledModule(id: "Study", kind: .devotional, name: "Writing")
        let keep = [
            LampInstalledModule(id: "Cafe\u{301}", kind: .notes, name: "Different bytes"),
            LampInstalledModule(id: "study", kind: .devotional, name: "Different case"),
            LampInstalledModule(id: "Study", kind: .translation, name: "Translation"),
        ]
        #expect(LibraryModel.installedShown([notes, writing] + keep, heldEditable: [notes.id, writing.id]) == keep)
    }

    @Test func searchReadsAModuleWhileSomethingIsHidden() async throws {
        try await withLibrary { model, _, notes, writing in
            let url = try ModuleMediaFixture.translation(id: "ONE", in: root)
            _ = try await model.library.install(from: url)
            await model.refreshNow()
            model.setModuleHidden("ONE", hidden: true)
            let ids = try #require(try await model.searchableModuleIDs())
            #expect(!ids.contains("ONE"))
            #expect(ids.contains(notes.id))
            #expect(ids.contains(writing.id))
            let hits = try await model.library.searchModules(query: "darkness", moduleIDs: ids)
            #expect(hits.map(\.moduleID) == [notes.id])
            #expect(hits.first?.moduleName == notes.name)
        }
    }

    @Test func enabledModulesAllowsAModuleOnlyWithPersonalContent() async throws {
        for personal in [false, true] {
            try await withLibrary(personal: personal) { model, _, notes, writing in
                let ids = [notes.id, writing.id]
                let policy = AgentModuleAccessPreferences.policy(
                    isEnabled: true, scope: .enabledModules, includesPersonalContent: personal,
                    modules: [], editableModuleIDs: ids, hiddenModuleIDs: [])
                let expected = LampAgentAccessPolicy(
                    allowedModuleIDs: personal ? Set(ids + LampPersonalModule.allCases.map(\.id)) : [],
                    includesPersonalContent: personal)
                #expect(policy == expected)
                await model.refreshNow()
                let written = try LampAgentAccessPolicyFile.read(from: model.agentAccessPolicyURL)
                #expect(written == expected)
                #expect(ReaderChatTurns.accessPolicy(
                    moduleAccessEnabled: true, moduleAccessScope: AgentModuleAccessScope.enabledModules.rawValue,
                    personalContentEnabled: personal, libraryModel: model) == expected)
            }
        }
    }

    @Test func aRenamedTranslationKeepsItsDefaultHighlightSetOnDelete() async throws {
        let temporary = TemporaryDefaults("lamp.highlights.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        temporary.defaults.set("ESV", forKey: "reader.translationID")
        let library = LampLibrary(rootURL: root)
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        #expect(model.selectedTranslationID == "ESV")
        let primary = try await library.ensureDefaultHighlightSet(translationID: "ESV")
        #expect(primary.id == "personal-highlights:ESVs")
        let other = try await library.saveHighlightSet(LampHighlightSet(name: "Study", translationID: "ESV"))
        try await model.deleteHighlightSet(id: primary.id)
        try await model.deleteHighlightSet(id: other.id)
        // Chosen before the reader moved here from that translation.
        let left = try await library.ensureDefaultHighlightSet(translationID: "KJV")
        try await model.deleteHighlightSet(id: left.id)
        let sets = try await library.highlightSets()
        #expect(Set(sets.map(\.id)) == [primary.id, left.id])

        // A highlight for the set just deleted doesn't bring it back.
        await #expect(throws: LampLibraryError.self) {
            try await model.saveVerseHighlight(
                reference: 43_003_016, startOffset: 0, endOffset: 3, style: .highlight, color: "FFCC00",
                setID: other.id, translationID: "ESV")
        }
        #expect(try await Set(library.highlightSets().map(\.id)) == [primary.id, left.id])
        #expect(try await library.verseHighlights().isEmpty)
        for (set, translation) in [(primary, "ESV"), (left, "KJV")] {
            try await model.saveVerseHighlight(
                reference: 43_003_016, startOffset: 0, endOffset: 3, style: .highlight, color: "FFCC00",
                setID: set.id, translationID: translation)
        }
        #expect(try await Set(library.verseHighlights().map(\.setID)) == [primary.id, left.id])
    }

    @Test func aRenamedTranslationOffersItsOriginalHighlightIDInSearch() {
        let choices = UnifiedSearchView.moduleChoices(
            kind: .highlights, modules: [], hidden: [], editable: [],
            translations: [.init(id: "ESV", kind: .translation, name: "ESV")], highlightSets: []
        )
        #expect(choices.map(\.id) == ["personal-highlights:ESVs"])
    }

    @Test func theHighlightEditorFallsBackToTheDefaultWhenItsSetIsGone() {
        func selection(_ id: String) -> String {
            VerseHighlightEditorView.selectionAfterRefresh(
                id, available: ["study", "other"], defaultID: "personal-highlights:KJVs"
            )
        }
        #expect(selection("other") == "other")
        #expect(selection("folded") == "personal-highlights:KJVs")
        #expect(selection("") == "personal-highlights:KJVs")
    }

    @Test func theSearchFilterOffersModulesOfTheKind() async throws {
        try await withLibrary { _, _, notes, writing in
            @MainActor func choices(_ kind: LampModuleKind?) -> [String: String] {
                Dictionary(uniqueKeysWithValues: UnifiedSearchView.moduleChoices(
                    kind: kind, modules: [], hidden: [], editable: [notes, writing],
                    translations: [], highlightSets: []).map { ($0.id, $0.name) })
            }
            #expect(choices(nil)[notes.id] == notes.name)
            #expect(choices(nil)[writing.id] == writing.name)
            #expect(choices(.notes) == ["personal-notes": "My Notes", notes.id: notes.name])
            #expect(choices(.devotional) == ["personal-devotionals": "My Writing", writing.id: writing.name])
            #expect(choices(.translation).isEmpty)
        }
    }

    @Test func allContentOffersBothKindsSharingAnID() async throws {
        try await withLibrary { _, _, notes, _ in
            let set = LampHighlightSet(id: notes.id, name: "Psalms", translationID: "ONE")
            let choices = UnifiedSearchView.moduleChoices(
                kind: nil, modules: [], hidden: [], editable: [notes],
                translations: [], highlightSets: [set, set])
            let shared = choices.filter { $0.id == notes.id }
            #expect(shared.map(\.name) == [notes.name, set.name])
            #expect(shared.map(\.kind) == [.notes, .highlights])
            for choice in choices {
                var id: String?
                var kind: LampModuleKind?
                let filter = UnifiedSearchView.ModuleFilter(
                    selection: Binding(get: { id }, set: { id = $0 }),
                    selectedKind: Binding(get: { kind }, set: { kind = $0 }),
                    availableModules: choices, translations: [])
                filter.choiceSelection.wrappedValue = choice.key
                #expect(id == choice.id)
                #expect(kind == (choice.id == notes.id ? choice.kind : nil))
                #expect(filter.choiceSelection.wrappedValue == choice.key)
            }
        }
    }

    @Test func anEditableChoiceExportsThatModule() async throws {
        try await withLibrary { model, _, notes, _ in
            let choice = ModuleExportChoice.editable(notes)
            #expect(choice.id == "editable:\(notes.id)")
            #expect(choice.exportIdentifier == notes.id)
            #expect(choice.supportedFormats == [.lamp, .markdown])
            let file = root.appendingPathComponent("notes.lamp")
            try await choice.export(from: model.library, format: .lamp, to: file)
            let other = LampLibrary(rootURL: root.appendingPathComponent("Other"))
            _ = try await other.importEditableModule(from: file)
            let imported = try await other.editableModules()
            #expect(imported.map(\.name) == [notes.name])
            let rows = try await other.verseNotes(reference: reference, moduleID: notes.id)
            #expect(rows.map(\.content) == [content])
            let markdown = root.appendingPathComponent("notes.md")
            try await choice.export(from: model.library, format: .markdown, to: markdown)
            let text = try String(contentsOf: markdown, encoding: .utf8)
            #expect(text.contains(content))

            try await model.library.deleteEditableModule(id: notes.id)
            await #expect(throws: LampLibraryError.moduleNotFound(notes.id)) {
                try await choice.export(from: model.library, format: .lamp, to: file)
            }
        }
    }

    /// One bad picture link once failed the whole export.
    @Test func aWritingWithABadPictureLinkIsExportedAsWritten() async throws {
        try await withLibrary { model, _, _, writing in
            let content = "Ash and dust. ![Sun](lamp-media://other/sun.png)"
            let choices = [
                (LampPersonalModule.writing.id, ModuleExportChoice.personal(.writing)),
                (writing.id, .editable(writing)),
            ]
            for (index, (moduleID, choice)) in choices.enumerated() {
                try await model.library.savePersonalDevotional(LampDevotional(
                    id: "lent-\(index)", moduleID: moduleID, moduleName: choice.name, title: "Lent", content: content
                ))
                let file = root.appendingPathComponent("writing-\(index).lamp")
                let faults = try await choice.export(from: model.library, format: .lamp, to: file)
                #expect(LampExportWithMedia.exported(choice.name, faults: faults) == """
                    Exported “\(choice.name)”.
                    “Lent” was included, but it links to another writing’s picture, “sun.png”.
                    """)
                #expect(LampExportWithMedia.exported("A", faults: faults + faults + faults + faults)?
                    .hasSuffix("\n1 more writing has a picture that couldn’t be used.") == true)
                #expect(LampExportWithMedia.exported("A", faults: Array(repeating: faults[0], count: 5))?
                    .hasSuffix("\n2 more writings have pictures that couldn’t be used.") == true)
                #expect(LampExportWithMedia.exported("A", faults: []) == nil)
                let id = LampExactID("lent-\(index)")
                let row = try #require(try LampPersonalWritingFile.rows(inFileAt: file, for: [id])[id])
                let words = LampPortableDevotionalMedia.plainMarkdown(from: row.contentJSON) ?? row.contentJSON
                #expect(words == content, "\(moduleID)")
            }
        }
    }

    /// Give LAMP_EDITABLE_MODULE_CAPTURES a directory, or use 1 for a temporary directory.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"] != nil))
    func theShelfAndSheetDrawOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"])
        let out = path.isEmpty || path == "1"
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lamp-captures-\(UUID().uuidString)")
            : URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await withLibrary { model, defaults, notes, _ in
            await model.refreshNow()
            let sync = LibrarySyncController(defaults: defaults, passwords: FakeSyncPasswords().seam)
            let shelf = InstalledModulesView(showImporter: {}).environmentObject(sync)
            let choices = LampPersonalModule.allCases.map(ModuleExportChoice.personal)
                + model.editableModules.map(ModuleExportChoice.editable)
            let sheet = ModuleExportWizard(choices: choices, initialChoiceID: ModuleExportChoice.editable(notes).id)

            let tab = SearchTab(query: "darkness", kind: .notes, moduleID: notes.id)
            await model.searchModules(tab.query, kind: tab.kind, moduleID: tab.moduleID)?.value
            try #require(model.moduleSearchResults.first?.moduleName == notes.name)
            // A borderless window has no toolbar. Put its actual module menu above the pane.
            let search = VStack(alignment: .leading) {
                UnifiedSearchView.ModuleFilter(
                    selection: .constant(tab.moduleID), selectedKind: .constant(tab.kind),
                    availableModules: UnifiedSearchView.moduleChoices(
                        kind: tab.kind, modules: model.modules, hidden: model.hiddenModuleIDs,
                        editable: model.editableModules, translations: model.translations,
                        highlightSets: model.highlightSets),
                    translations: model.translations
                ).padding()
                UnifiedSearchView(
                    tabs: .constant(SearchTabCollection(tabs: [tab])), showImporter: {},
                    openReference: { _, _ in }, openBook: { _ in }, openKind: { _ in },
                    openDictionaryEntry: { _, _ in })
            }
            for dark in [false, true] {
                @MainActor func draw(_ view: some View, _ name: String, _ width: CGFloat, _ height: CGFloat) async throws {
                    let url = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    try await capture(view.environmentObject(model).defaultAppStorage(defaults),
                                size: CGSize(width: width, height: height), dark: dark, to: url)
                }
                try await draw(shelf, "personal", 960, 550)
                try await draw(sheet, "export", 540, 440)
                try await draw(search, "search", 1000, 570)
            }
        }
    }

    func capture(
        _ view: some View, size: CGSize, dark: Bool, to url: URL,
        ready: (NSView) -> Bool = { _ in true }
    ) async throws {
        let host = NSHostingView(rootView: view
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<1000 {
            if ready(host) { break }
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        try #require(ready(host))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        print(url.path)
    }
}

extension EditableModuleListsTests {
    @Test func aModuleNoteMarksTheVerseButStaysOutOfReaderChat() async throws {
        try await withLibrary { model, _, notes, _ in
            let url = try ModuleMediaFixture.translation(id: "ONE", in: root)
            _ = try await model.library.install(from: url)
            await model.refreshNow()
            let chapter = try await model.chapterContents(translationID: "ONE", book: 43, chapter: 1)
            model.absorbChapterContents(chapter)
            #expect(model.hasOwnNote(for: reference))
            #expect(model.notedReferences.contains(reference))
            #expect(!model.hasPersonalNote(for: reference))
            #expect(!model.hasInstalledNote(for: reference))
            try await model.savePersonalNote(
                reference: reference, moduleID: notes.id, title: nil, content: "", verseReferences: [], footnotes: [])
            #expect(!model.hasOwnNote(for: reference))
            #expect(!model.notedReferences.contains(reference))
        }
    }

    @Test func chapterContentsReadsEveryEditableNotesModule() async throws {
        try await withLibrary { model, _, first, _ in
            let url = try ModuleMediaFixture.translation(id: "ONE", in: root)
            _ = try await model.library.install(from: url)
            let second = try await model.library.createEditableModule(kind: .notes, name: "Questions")
            try await model.library.setPersonalVerseNote(reference: reference, moduleID: second.id, content: "Why?")
            try await model.library.setPersonalVerseNote(reference: reference + 1000, moduleID: second.id, content: "Next")
            await model.refreshNow()
            let chapter = try await model.chapterContents(translationID: "ONE", book: 43, chapter: 1)
            #expect(Array(chapter.editableNotesByReference.keys) == [reference])
            #expect(chapter.editableNotesByReference[reference]?.map(\.moduleID) == [first.id, second.id])
            #expect(chapter.noteReferences.isEmpty)
            #expect(chapter.installedNotesByReference.isEmpty)
            model.absorbChapterContents(chapter)
            #expect(model.editableNotesByReference == chapter.editableNotesByReference)
            try await model.library.deleteEditableModule(id: first.id)
            await model.refreshNow()
            model.absorbChapterContents(try await model.chapterContents(translationID: "ONE", book: 43, chapter: 1))
            #expect(model.editableNotesByReference[reference]?.map(\.moduleID) == [second.id])
        }
    }

    @Test func savingANoteWritesOnlyToItsModule() async throws {
        try await withLibrary { model, _, notes, _ in
            try await model.savePersonalNote(
                reference: reference, moduleID: notes.id, title: "John", content: "New text",
                verseReferences: [reference], footnotes: [])
            let saved = try await model.library.verseNotes(reference: reference, moduleID: notes.id)
            #expect(saved.map(\.content) == ["New text"])
            #expect(try await model.personalNote(for: reference, moduleID: notes.id) == saved.first)
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(model.editableNotesByReference[reference] == saved)
            #expect(model.hasOwnNote(for: reference))
            #expect(!model.hasPersonalNote(for: reference))
        }
    }

    @Test func noteChoicePersistsAndFallsBackAfterDeletion() async throws {
        try await withLibrary { model, defaults, notes, _ in
            await model.refreshNow()
            model.preferredNoteModuleID = notes.id
            #expect(defaults.string(forKey: "notes.moduleID") == notes.id)
            let reopened = LibraryModel(library: model.library, defaults: defaults, agentApplicationSupportURL: nil)
            await reopened.refreshNow()
            #expect(reopened.preferredNoteModuleID == notes.id)
            try await model.library.deleteEditableModule(id: notes.id)
            await reopened.refreshNow()
            #expect(reopened.preferredNoteModuleID == LampPersonalModule.notes.id)
        }
    }

    @Test func aPictureGoesInTheModuleMediaFolder() async throws {
        try await withLibrary { model, _, notes, _ in
            let source = root.appendingPathComponent("light.png")
            let png = try #require(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
            try png.write(to: source)
            let destination = NoteMediaDestination(reference: reference, moduleID: notes.id)
            let stored = try await destination.store(source, in: model.library)
            let folder = try #require(LampPortableDevotionalMedia.folderURL(
                rootURL: model.library.rootURL, scope: .note, ownerID: LampLibrary.noteModuleMediaOwnerID(notes.id)))
            #expect(stored.deletingLastPathComponent().path == folder.path)
            #expect(try Data(contentsOf: stored) == png)
            #expect(NoteMediaDestination(reference: reference, moduleID: LampPersonalModule.notes.id).ownerID
                == LampLibrary.noteMediaOwnerID(reference))
        }
    }

    @Test func otherNotesNameEachModuleAndExcludeTheEditor() async throws {
        try await withLibrary { model, _, first, _ in
            let second = try await model.library.createEditableModule(kind: .notes, name: "Questions")
            await model.refreshNow()
            let personal = try await model.library.setPersonalVerseNote(reference: reference, content: "My thought")
            let a = try #require(try await model.personalNote(for: reference, moduleID: first.id))
            let b = try #require(try await model.library.setPersonalVerseNote(
                reference: reference, moduleID: second.id, content: "Why?"))
            let rows = NamedNote.rows(personal: personal, editable: [a, b], excluding: first.id, model: model)
            #expect(rows.map(\.name) == ["My Notes", second.name])
            #expect(rows.map { $0.note.content } == ["My thought", "Why?"])
            let others = NamedNote.rows(
                personal: personal, editable: [a, b], excluding: LampPersonalModule.notes.id, model: model)
            #expect(others.map(\.name) == [first.name, second.name])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"] != nil))
    func noteHeadingsAndOtherNotesDrawOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"])
        let out = path.isEmpty || path == "1"
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lamp-captures-\(UUID().uuidString)")
            : URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await withLibrary { model, defaults, notes, _ in
            await model.refreshNow()
            let personal = try await model.library.setPersonalVerseNote(reference: reference, content: "In the beginning.")
            let module = try #require(try await model.personalNote(for: reference, moduleID: notes.id))
            let rows = NamedNote.rows(personal: personal, editable: [module], excluding: nil, model: model)
            let selection = Binding.constant(LampExactID(notes.id))
            let view = VStack(alignment: .leading, spacing: 16) {
                NoteModuleHeading(modules: [], selection: selection)
                NoteModuleHeading(modules: [notes], selection: selection)
                Text(LampBibleReferenceFormatter.describeRange(from: reference, to: reference)).font(.headline)
                OtherNotes(rows: rows) { _ in }
            }
            .padding(20)
            .frame(width: 380, height: 440, alignment: .topLeading)
            .environmentObject(model)
            .defaultAppStorage(defaults)
            for dark in [false, true] {
                let url = out.appendingPathComponent("notes-\(dark ? "dark" : "light").png")
                // Each note starts with a progress view while its Markdown renders.
                // Wait for both to be replaced before taking the bitmap.
                var rendered = 0
                try await capture(
                    view.progressViewStyle(NotePreviewProgress { rendered += 1 }),
                    size: CGSize(width: 380, height: 440), dark: dark, to: url,
                    ready: { _ in rendered == rows.count }
                )
            }
        }
    }
}

private struct NotePreviewProgress: ProgressViewStyle {
    let finished: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onDisappear(perform: finished)
    }
}

extension EditableModuleListsTests {
    @Test func aChangeOfModuleLeavesTheUnsavedDraftInItsOwn() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            let personal = LampPersonalModule.notes.id
            // The pane knows of a keystroke as soon as the page reports it.
            let draft = pane.typeNote("Edited", at: reference, in: model)
            #expect(pane.chooseNoteModule(personal, in: model))
            #expect(pane.target(in: model).id == personal && model.preferredNoteModuleID == personal)
            #expect(pane.unsavedNotes == [NoteDraftKey(reference, notes.id)])
            pane.showUnsavedNote(draft)
            #expect(pane.target(in: model).id == notes.id)
            #expect(pane.openNoteDraft(on: reference, in: pane.target(in: model)) === draft)
            // Back in My Notes, the draft still saves to its own module.
            pane.chooseNoteModule(personal, in: model)
            await draft.submit(studyPane: pane, model: model).value
            #expect(!draft.hasUnsavedEdits && pane.target(in: model).id == personal)
            let saved = try await model.personalNote(for: reference, moduleID: notes.id)
            #expect(saved?.content == "Edited")
            #expect(try await model.personalNote(for: reference) == nil)
        }
    }

    @Test func firstReadCannotMoveADraft() async throws {
        try await withLibrary { model, _, notes, _ in
            model.preferredNoteModuleID = notes.id
            let pane = StudyPaneState()
            pane.resolveNoteTarget(in: model)
            pane.typeNote("Typed", at: reference, in: model)
            await model.refreshNow()
            #expect(model.preferredNoteModuleID == notes.id)
            pane.resolveNoteTarget(in: model, firstRead: true)
            #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
        }
    }

    @Test func anUnsavedNoteElsewhereDoesNotKeepThePaneOnAMissingModule() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.typeNote("Typed", at: reference, in: model)
            pane.chooseNoteModule(notes.id, in: model)
            try await model.library.deleteEditableModule(id: notes.id)
            await model.refreshNow()
            pane.resolveNoteTarget(in: model)
            #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
        }
    }

    @Test func missingChoiceFallsBackAndNamesTheMissingModule() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            let original = pane.target(in: model)
            try await model.library.deleteEditableModule(id: notes.id)
            await model.refreshNow()
            pane.resolveNoteTarget(in: model)
            #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
            #expect(original.message(for: LampLibraryError.moduleNotFound(notes.id))
                == "The notes module “Gospel Study” is no longer available.")
        }
    }

    @Test func deletedModuleSavesDraftInMyNotesAndExplainsWhy() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            pane.typeNote("Typed", at: reference, in: model)
            try await model.library.deleteEditableModule(id: notes.id)
            await model.refreshNow()
            pane.resolveNoteTarget(in: model)
            let target = pane.target(in: model)
            #expect(target.id == notes.id)
            #expect(target.pickerID(in: model).string == LampPersonalModule.notes.id)
            try await pane.saveNote(in: model, to: target, reference: reference,
                                    title: "John", content: "Keep me", verseReferences: [reference], footnotes: [])
            let saved = try #require(try await model.personalNote(for: reference))
            #expect(saved.title == "John")
            #expect(saved.content == "Keep me")
            #expect(model.hasPersonalNote(for: reference))
            #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
            #expect(pane.noteNotice == "Gospel Study was deleted, so this note was saved in My Notes.")
        }
    }

    @Test func deletionBeforeRefreshKeepsBothNotesOnTheVerse() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            pane.typeNote("Typed", at: reference, in: model)
            try await model.library.setPersonalVerseNote(
                reference: reference, title: "First", content: "Original", verseReferences: [reference],
                footnotes: [.init(id: "a", content: "One")], mediaJSON: "[]")
            try await model.library.deleteEditableModule(id: notes.id)
            try await pane.saveNote(in: model, to: pane.target(in: model), reference: reference,
                                    title: "Second", content: "Draft[^a]", verseReferences: [reference, reference + 1],
                                    footnotes: [.init(id: "a", content: "Two")])
            let saved = try #require(try await model.personalNote(for: reference))
            #expect(saved.title == "First")
            #expect(saved.content == "Original\n\n---\n\nSecond\n\nDraft[^a-copy]")
            #expect(saved.verseReferences == [reference, reference + 1])
            #expect(saved.footnotes.map(\.content) == ["One", "Two"])
            #expect(saved.mediaJSON == "[]")
            #expect(model.preferredNoteModuleID == LampPersonalModule.notes.id)
        }
    }

    @Test func changingModuleHandsTheQuoteToTheNextEditor() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            let quote = StudyPaneState.NoteQuote(reference: reference + 1, text: "The Word")
            pane.chooseNoteModule(notes.id, in: model, seed: quote)
            #expect(pane.noteQuote == quote)
        }
    }

    @Test func collapsedCardPrefersTheChosenModuleThenMyNotes() {
        let a = LampVerseNote(moduleID: "A", reference: reference, content: "A")
        let b = LampVerseNote(moduleID: "B", reference: reference, content: "B")
        let installed = LampVerseNote(moduleID: "C", reference: reference, content: "C")
        let group = NoteGroup(id: reference, endReference: nil, verse: nil, hasPersonalNote: true,
                              editableNotes: [a, b], installedNotes: [installed])
        #expect(group.preview(in: "B") == b)
        #expect(group.preview(in: "Missing") == nil)
        #expect(group.preview(in: LampPersonalModule.notes.id) == nil)
    }

    @Test func dirtyVerseDoesNotOpenAnEmptyEditorOnAnotherVerse() {
        let group = NoteGroup(id: reference, endReference: nil, verse: nil, hasPersonalNote: false,
                              editableNotes: [], installedNotes: [])
        #expect(group.needsEditor(composing: nil, requested: nil, isUnsaved: true))
        #expect(!group.needsEditor(composing: reference + 1, requested: nil, isUnsaved: false))
    }

    @Test func readerOffersEditOnlyForThePanesTarget() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            try await model.savePersonalNote(reference: reference, moduleID: notes.id, title: nil,
                                             content: "Module", verseReferences: [reference], footnotes: [])
            #expect(model.hasOwnNote(for: reference))
            #expect(!pane.hasNoteInTarget(reference, in: model))
            pane.chooseNoteModule(notes.id, in: model)
            model.preferredNoteModuleID = LampPersonalModule.notes.id
            #expect(pane.hasNoteInTarget(reference, in: model))
            try await model.savePersonalNote(reference: reference + 1, title: nil, content: "Mine",
                                             verseReferences: [reference + 1], footnotes: [])
            #expect(!pane.hasNoteInTarget(reference + 1, in: model))
        }
    }

    @Test func savingAnEarlierModuleKeepsTheChapterOrder() async throws {
        try await withLibrary { model, _, first, _ in
            let second = try await model.library.createEditableModule(kind: .notes, name: "Questions")
            await model.refreshNow()
            for id in [first.id, second.id, first.id] {
                try await model.savePersonalNote(reference: reference, moduleID: id, title: nil,
                                                 content: "Saved", verseReferences: [reference], footnotes: [])
            }
            #expect(model.editableNotesByReference[reference]?.map(\.moduleID) == [first.id, second.id])
        }
    }

    @Test func otherPersonalNoteReloadsOnSaveAndChapterRefresh() async throws {
        try await withLibrary { model, _, _, _ in
            let url = try ModuleMediaFixture.translation(id: "ONE", in: root)
            _ = try await model.library.install(from: url)
            await model.refreshNow()
            let token = UUID()
            try await model.savePersonalNote(reference: reference, title: nil, content: "One",
                                             verseReferences: [reference], footnotes: [])
            let first = model.personalNoteLoad(reference, token: token)
            try await model.savePersonalNote(reference: reference, title: nil, content: "Two",
                                             verseReferences: [reference], footnotes: [])
            let second = model.personalNoteLoad(reference, token: token)
            #expect(first != second)
            try await model.library.setPersonalVerseNote(reference: reference, content: "Three")
            model.absorbChapterContents(try await model.chapterContents(translationID: "ONE", book: 43, chapter: 1))
            #expect(model.personalNoteLoad(reference, token: token) != second)
        }
    }
}

extension EditableModuleListsTests {
    @Test func recoveryDropsMissingPicturesFromANewNote() async throws {
        try await recoverPictures(existing: false)
    }

    @Test func recoveryDropsMissingPicturesBelowTheDivider() async throws {
        try await recoverPictures(existing: true)
    }

    private func recoverPictures(existing: Bool) async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            pane.typeNote("Typed", at: reference, in: model)
            let library = model.library
            let source = root.appendingPathComponent("light.png")
            try Data([1, 2, 3]).write(to: source)
            let module = NoteMediaDestination(reference: reference, moduleID: notes.id)
            let lost = try await module.store(source, in: library)
            let personal = NoteMediaDestination(reference: reference, moduleID: LampPersonalModule.notes.id)
            func picture(_ id: String, _ file: URL, addingTo json: String? = nil) throws -> String {
                try LampPortableDevotionalMedia.appending(
                    LampMediaReference(id: id, type: .image, filename: file.lastPathComponent, mimeType: "image/png"),
                    to: json)
            }
            var media = try picture("lost", lost)
            if existing {
                let original = try await personal.store(source, in: library)
                try await library.setPersonalVerseNote(reference: reference, content: "![Original](media/first)",
                                                       mediaJSON: picture("first", original))
                let kept = try await personal.store(source, in: library)
                media = try picture("kept", kept, addingTo: media)
            }
            try await library.deleteEditableModule(id: notes.id)
            #expect(!FileManager.default.fileExists(atPath: lost.path))
            let extra = existing ? " ![Light](media/kept)" : ""
            try await pane.saveNote(in: model, to: pane.target(in: model), reference: reference,
                                    title: nil, content: "See ![Dawn](media/lost)." + extra,
                                    verseReferences: [reference], footnotes: [], mediaJSON: media)
            let saved = try #require(try await model.personalNote(for: reference))
            let prefix = existing ? "![Original](media/first)\n\n---\n\n" : ""
            #expect(saved.content == prefix + "See Dawn." + extra)
            let ids = LampMediaReference.list(fromJSON: saved.mediaJSON).map(\.id)
            #expect(ids == (existing ? ["first", "kept"] : []))
            #expect(pane.noteNotice?.contains("Its pictures could not be kept.") == true)
            let gather = LampSyncLocalFiles.noteMedia(for: [saved], remoteModuleID: "notes",
                                                     inLibraryAt: library.rootURL)
            #expect(gather.missing.isEmpty)
        }
    }

    @Test func attachingAfterDeletionCannotRecreateTheModuleFolder() async throws {
        try await withLibrary { model, _, notes, _ in
            let destination = NoteMediaDestination(reference: reference, moduleID: notes.id)
            let source = root.appendingPathComponent("light.png")
            try Data([1]).write(to: source)
            try await model.library.deleteEditableModule(id: notes.id)
            do {
                _ = try await destination.store(source, in: model.library)
                Issue.record("Accepted a picture for a deleted module")
            } catch LampLibraryError.moduleNotFound(let id) {
                #expect(id == notes.id)
            }
            let folder = try #require(LampPortableDevotionalMedia.folderURL(
                rootURL: model.library.rootURL, scope: .note, ownerID: destination.ownerID))
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func emptyRecoveryLeavesThePersonalLedgerAlone() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            pane.typeNote("Typed", at: reference, in: model)
            try await model.library.deleteEditableModule(id: notes.id)
            let before = try await model.library.personalDeletionLedger()
            try await pane.saveNote(in: model, to: pane.target(in: model), reference: reference,
                                    title: nil, content: " ", verseReferences: [reference], footnotes: [])
            #expect(try await model.library.personalDeletionLedger() == before)
            #expect(try await model.personalNote(for: reference) == nil)
            #expect(pane.noteNotice?.contains("saved in My Notes") != true)
        }
    }

    @Test func recoveryAfterLeavingTheVerseStillSwitchesAndExplains() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            let draft = pane.typeNote(content, at: reference, in: model)
            let submitted = pane.target(in: model)
            try await model.library.deleteEditableModule(id: notes.id)
            pane.closeNoteDraft(draft)
            try await pane.saveNote(in: model, to: submitted, reference: reference,
                                    title: nil, content: content, verseReferences: [reference], footnotes: [])
            #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
            #expect(model.preferredNoteModuleID == LampPersonalModule.notes.id)
            #expect(pane.noteNotice == "Gospel Study was deleted, so this note was saved in My Notes.")
        }
    }
}

extension EditableModuleListsTests {
    private func writing(_ module: LampEditableModule, id: String, text: String = "The light shines.") -> LampDevotional {
        LampDevotional(id: id, moduleID: module.id, moduleName: module.name, title: "Light",
                       seriesName: "John", content: text, isEditable: true)
    }

    @Test func writingRowsAndSearchOnlyAddEditableModuleNames() async throws {
        try await withLibrary { _, _, _, module in
            let mine = LampPersonalModule.writing
            let draft = LampDevotional(id: "a", moduleID: mine.id, moduleName: mine.name,
                                       title: "Light", content: "", isEditable: true)
            let installed = LampDevotional(id: "b", moduleID: "books", moduleName: "Books",
                                           title: "Light", seriesName: "John", content: "", isEditable: false)
            let standalone = LampDevotional(id: "d", moduleID: "books", moduleName: "Books",
                                             title: "Light", content: "", isEditable: false)
            #expect(standalone.writingRowMetadata(date: nil, duration: nil) == "Books")
            let study = writing(module, id: "c")
            for sidebar in [false, true] {
                #expect(draft.writingRowMetadata(date: nil, duration: nil, sidebar: sidebar) == "Empty draft")
                #expect(study.writingRowMetadata(date: nil, duration: nil, sidebar: sidebar)
                    == (sidebar ? module.name : module.name + " · John"))
            }
            #expect(installed.writingRowMetadata(date: nil, duration: nil) == "John")
            #expect(!DevotionalsView.matchesWhatTheRowShows(installed, "books"))
            #expect(!DevotionalsView.matchesWhatTheRowShows(draft, "writing"))
            #expect(!draft.matchesWritingSidebar("writing"))
            #expect(DevotionalsView.matchesWhatTheRowShows(study, module.name))
            #expect(study.matchesWritingSidebar(module.name))
        }
    }

    @Test func paneUsesOnlyTheCurrentEditorsLoadedID() {
        let request = DevotionalEditorRequest(devotionalID: "mine")
        let previous = DevotionalEditorRequest(devotionalID: "other")
        let old = WritingEditorLocation(request: previous, loadedID: "other")
        #expect(old.writingID(for: request) == "mine")
        #expect(old.writingID(for: DevotionalEditorRequest()) == nil)
        #expect(WritingEditorLocation(request: request, loadedID: nil).writingID(for: request) == "mine")
        let copied = WritingEditorLocation(request: request, loadedID: "copy")
        #expect(copied.writingID(for: request) == "copy")
        let reopened = DevotionalEditorRequest(opening: "mine", replacing: request)
        #expect(copied.writingID(for: reopened) == "mine")
    }

    @Test func recoveredCopyKeepsRestoresAndDirtyCompanionsAwayFromTheOriginal() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let text = "The red fox."
        let review = LampWritingReview(writingID: "old").markingAssistantChange(from: "The fox.", to: text)
        let mark = try #require(review.marks.first?.id)
        guard case .plan(let plan) = review.restoring(marks: [mark], in: text) else {
            Issue.record("No restore plan"); return
        }
        let obligations = WritingReviewObligations(fileURL: root.appendingPathComponent("owed.json"))
        let owed = WritingReviewSession.OwedRestore(
            restore: .init(base: text, restored: plan.applied(to: text), plan: plan), held: text)
        obligations.owe(owed, for: "old")
        let chatDraft = WritingProse()
        chatDraft.set(text)
        let recovered = chatDraft.forRecoveredCopy(updatingLinks: { $0 })
        #expect(recovered.currentText == text)
        recovered.set("New edits")
        #expect(chatDraft.currentText == text)
        let old = WritingWorkspaceDocuments()
        let url = root.appendingPathComponent("notes.md")
        try Data("Other text".utf8).write(to: url)
        old.set([.init(url: url, text: "Unsaved", persistedText: "Before")])
        let files = WorkspaceRecoveryFiles(workspace: root.appendingPathComponent("new"), writingID: "new",
                                           localRoot: root.appendingPathComponent("recovery"))
        let queue = WorkspaceRecoveryQueue(writes: LampPendingWrites()) { Issue.record(Comment(rawValue: $0)) }
        let fresh = old.forRecoveredCopy(from: "old", files: files, queue: queue,
                                         obligations: obligations, restores: [owed.id])
        await fresh.exit.waitForRecovery()
        #expect(obligations.isEmpty(for: "old"))
        #expect(obligations.owing(for: WritingReviewKey(writingID: "new")).map(\.id) == [owed.id])
        #expect(fresh.all.isEmpty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Other text")
        let copies = await files.copies(for: "notes.md") { Issue.record(Comment(rawValue: $0)) }
        let entry = try #require(copies.first)
        #expect(try await entry.load().afterMarkdown == "Unsaved")
    }

    /// The page and the Markdown view hold the old documents until they are
    /// drawn again, and a page let go answers later. Only what they bring
    /// that was not there is kept, from a document in front or out of sight.
    @Test(arguments: [true, false]) func aDocumentTypedInAfterARecoveryIsKeptAgain(isShown: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = WritingWorkspaceDocuments(), names = ["clean.md", "unsaved.md"]
        old.set(names.map {
            .init(url: root.appendingPathComponent($0), text: $0 == "clean.md" ? "Saved" : "Unsaved", persistedText: "Saved")
        })
        let bindings = names.map { old.surfaceTextBinding($0) { isShown } }
        let files = WorkspaceRecoveryFiles(workspace: root.appendingPathComponent("new"), writingID: "new",
                                           localRoot: root.appendingPathComponent("recovery"))
        let queue = WorkspaceRecoveryQueue(writes: LampPendingWrites()) { Issue.record(Comment(rawValue: $0)) }
        let fresh = old.forRecoveredCopy(
            from: "old", files: files, queue: queue,
            obligations: WritingReviewObligations(fileURL: root.appendingPathComponent("owed.json")), restores: [])
        func kept(_ name: String) async throws -> [String] {
            await fresh.exit.waitForRecovery()
            var words: [String] = []
            for copy in await files.copies(for: name, report: { Issue.record(Comment(rawValue: $0)) }) {
                #expect(copy.writingID == "new")
                words.append(try await copy.load().afterMarkdown)
            }
            return words.sorted()
        }
        for binding in bindings { binding.wrappedValue = binding.wrappedValue }
        #expect(try await kept("clean.md") == [])
        #expect(try await kept("unsaved.md") == ["Unsaved"])
        for binding in bindings { binding.wrappedValue += ", then more" }
        #expect(try await kept("clean.md") == ["Saved, then more"])
        #expect(try await kept("unsaved.md") == ["Unsaved", "Unsaved, then more"])
        #expect(fresh.all.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") } == [])
    }

    @Test func autosavePrefersHeldRowDuringInstallRemoval() async throws {
        try await withLibrary { model, _, _, module in
            let library = model.library
            let saved = try await library.savePersonalDevotional(writing(module, id: "entry"))
            let file = root.appendingPathComponent("study.lamp")
            try await library.editableModuleArchive(id: module.id).write(to: file)
            // Recreate an interrupted conversion with the installed database still in place.
            let other = LampLibrary(rootURL: root.appendingPathComponent("other"))
            _ = try await other.install(from: file)
            let db = try #require(other.installedDatabaseURL(moduleID: module.id))
            let folder = library.rootURL.appendingPathComponent("Databases")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: db, to: folder.appendingPathComponent(db.lastPathComponent))
            let installed = try await library.devotional(moduleID: module.id, id: saved.id)
            try #require(installed?.isEditable == false)
            _ = try await model.saveHeldWriting(writing(module, id: saved.id, text: "Edited"),
                                                heldAt: saved.lastModified, mayPutBack: { true })
            #expect(model.devotionals.first?.isEditable == true)
            #expect(model.devotionals.first?.content == "Edited")
            await model.refreshNow()
            #expect(model.devotionals.first?.isEditable == true)
            #expect(model.devotionals.first?.content == "Edited")
        }
    }

    @Test func emptyModuleRemainsAFilterUntilDeleted() async throws {
        try await withLibrary { model, _, _, module in
            await model.refreshNow()
            _ = try await model.savePersonalDevotional(writing(module, id: "entry"))
            try await model.deletePersonalDevotional(id: "entry", moduleID: module.id)
            #expect(model.devotionals.isEmpty)
            #expect(model.writingModuleIDs.contains(LampExactID(module.id)))
            #expect(model.writingModuleName(module.id) == module.name)
            #expect(model.writingModuleIDs.contains(LampExactID(LampPersonalModule.writing.id)))
            try await model.library.deleteEditableModule(id: module.id)
            await model.refreshNow()
            #expect(!model.writingModuleIDs.contains(LampExactID(module.id)))
        }
    }

    @Test func missingWritingModuleExplainsRecoveryAndDeletion() async throws {
        try await withLibrary { model, _, _, module in
            _ = try await model.savePersonalDevotional(writing(module, id: "entry"))
            try await model.library.deleteEditableModule(id: module.id)
            #expect(WritingGoneElsewhereNotice.message(moduleGone: true).contains("My Writing"))
            #expect(WritingGoneElsewhereNotice.message(moduleGone: false).contains("brings it back"))
            for moduleGone in [true, false] {
                let here = WritingGoneElsewhereNotice.message(moduleGone: moduleGone, deletedHere: true)
                #expect(here.contains("deleted on this Mac") && here.contains("Recovery Copies"))
                #expect(!here.contains("brings it back") && !here.contains("My Writing"))
            }
            do {
                try await model.deletePersonalDevotional(id: "entry", moduleID: module.id)
                Issue.record("Expected a missing module")
            } catch {
                #expect(error.localizedDescription.contains("already deleted"))
                #expect(model.devotionals.isEmpty)
            }
        }
    }

    @Test func writingListIncludesPersonalInstalledAndEditableRows() async throws {
        try await withLibrary { model, _, _, module in
            let library = model.library
            let mine = LampPersonalModule.writing
            let personal = try await library.savePersonalDevotional(LampDevotional(
                id: "personal", moduleID: mine.id, moduleName: mine.name, title: "Personal", content: "My text"))
            let document = try await library.personalDevotionalDocument(id: personal.id)
            let file = root.appendingPathComponent(document.suggestedModuleFilename)
            _ = try LampModuleCompiler().compile(data: document.jsonData, sourceFilename: document.suggestedJSONFilename,
                                                 destinationURL: file)
            let installed = try await library.install(from: file)
            let second = try await library.createEditableModule(kind: .devotional, name: "Questions")
            for m in [module, second] { _ = try await library.savePersonalDevotional(writing(m, id: UUID().uuidString)) }
            await model.refreshNow()
            #expect(Set(model.devotionals.map(\.moduleID)) == [mine.id, installed.id, module.id, second.id])
            let listed = try #require(model.devotionals.first { $0.moduleID == module.id })
            #expect(listed.isEditable && listed.moduleName == module.name)
            #expect(model.devotionals.first { $0.moduleID == installed.id }?.isEditable == false)
        }
    }

    @Test func writingDraftStartsInTheRequestedModule() async throws {
        try await withLibrary { model, _, _, module in
            await model.refreshNow()
            let request = DevotionalEditorRequest(moduleID: module.id)
            let target = request.draftDestination(in: model.editableWritingModules)
            let draft = LampDevotional(id: UUID().uuidString, moduleID: target.id, moduleName: target.name,
                                       title: "Morning", content: "Light", isEditable: true)
            _ = try await model.saveHeldWriting(draft, heldAt: nil, mayPutBack: { true })
            #expect(try await model.library.devotional(moduleID: module.id, id: draft.id)?.content == "Light")
            #expect(try await model.library.personalDevotional(id: draft.id) == nil)
        }
    }

    @Test func writingAutosaveReadsOneModuleRow() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            let saved = try await model.library.savePersonalDevotional(writing(module, id: id))
            await model.refreshNow()
            // A full list read would also pick up this unrelated row.
            _ = try await model.library.savePersonalDevotional(writing(module, id: UUID().uuidString))
            _ = try await model.saveHeldWriting(writing(module, id: id, text: "Edited"), heldAt: saved.lastModified,
                                                mayPutBack: { true })
            let row = try #require(try await model.library.devotional(moduleID: module.id, id: id))
            #expect(row.content == "Edited")
            #expect(model.devotionals == [row])
            #expect(try await model.library.personalDevotional(id: id) == nil)
        }
    }

    @Test func writingDeletionSweepsTheModuleWritingsDeck() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            _ = try await model.library.savePersonalDevotional(writing(module, id: id))
            await model.refreshNow()
            let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
            var deck = LampPresentationDeck(title: "Light", slides: [
                .init(layout: .scripture, blocks: [.init(kind: .title, text: "Light")])
            ])
            deck.source = LampPresentationSource(kind: .devotional, id: id)
            let url = try store.save(deck)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                                  ofItemAtPath: url.path)
            try #require(store.decks().count == 1)
            try await model.deletePersonalDevotional(id: id)
            #expect(try await model.library.devotional(moduleID: module.id, id: id) == nil)
            #expect(try store.decks().isEmpty)
            #expect(model.devotionals.isEmpty)
        }
    }

    /// As a deletion on another device leaves it. Nothing deleted on this Mac
    /// is recovered.
    private func deleteElsewhere(_ module: LampEditableModule, in model: LibraryModel) async throws {
        try await model.library.deleteEditableModule(id: module.id)
        try await DatabaseQueue(path: model.library.rootURL.appendingPathComponent("UserData.sqlite").path).write {
            try $0.execute(sql: "UPDATE absent_writings SET deleted_here = 0")
        }
    }

    @Test func recoveredWritingFollowsTheNewWindowValueWithoutReloading() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            let request = DevotionalEditorRequest(devotionalID: id, moduleID: module.id)
            let original = try await model.library.savePersonalDevotional(writing(module, id: id))
            try await deleteElsewhere(module, in: model)
            var recovery: LampWritingRecovery?
            let result = try await model.saveHeldWriting(original, heldAt: original.lastModified,
                                                         onRecovery: { recovery = $0 }, mayPutBack: { true })
            let saved = try #require(recovery?.writing)
            #expect(result == .saved(saved, putBack: true))
            #expect(saved.id != id && saved.moduleID == LampPersonalModule.writing.id)
            #expect(model.writingsPutBack[LampExactID(saved.id)]?.message ==
                    "\(module.name) was deleted, so “Light” was saved in My Writing as a new item.")
            let location = WritingEditorLocation(request: request, loadedID: saved.id)
            let window = DevotionalEditorRequest(devotionalID: saved.id)
            let editor = location.editor(forWindow: window)
            #expect(editor.editorIdentity == request.editorIdentity)
            #expect(location.writingID(for: editor) == saved.id)
            let reopened = DevotionalEditorRequest(opening: id, replacing: editor)
            #expect(location.writingID(for: location.editor(forWindow: reopened)) == id)
        }
    }

    @Test func writingRecoveryChangesTheIDAndDropsLostPictures() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            let saved = try await model.library.savePersonalDevotional(writing(module, id: id))
            await model.refreshNow()
            try await deleteElsewhere(module, in: model)
            var edits = writing(module, id: id, text: "Edited ![Light](media/sun) ![](lamp-media://\(id)/sun.jpg)")
            edits.mediaJSON = #"[{"id":"sun","filename":"sun.jpg","type":"image"}]"#
            let result = try await model.saveHeldWriting(edits, heldAt: saved.lastModified, mayPutBack: { true })
            guard case .saved(let recovered, putBack: true) = result else { Issue.record("Missing copy"); return }
            #expect(recovered.id != id && UUID(uuidString: recovered.id) != nil)
            #expect(try await model.library.personalDevotional(id: id) == nil)
            #expect(try await model.library.personalDevotional(id: recovered.id) == recovered)
            #expect(recovered.content == "Edited Light [Picture unavailable]")
            #expect(LampMediaReference.list(fromJSON: recovered.mediaJSON).isEmpty)
            #expect(model.devotionals == [recovered])
            let message = "\(module.name) was deleted, so “Light” was saved in My Writing as a new item."
                + " Its pictures and recordings could not be kept."
            #expect(model.startedWritingMessage == message)
            #expect(model.writingsPutBack[LampExactID(recovered.id)]?.message == message)
            #expect(model.writingsPutBack[LampExactID(id)] == nil)
        }
    }

    @Test func writingDraftKeepsPicturesThatSurvivedModuleDeletion() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            let source = root.appendingPathComponent("sun.jpg")
            try Data([1, 2, 3]).write(to: source)
            let file = try await model.library.storePersonalMedia(from: source, scope: .devotional, ownerID: id)
            var draft = writing(module, id: id, text: "![Light](media/sun)")
            draft.mediaJSON = try LampPortableDevotionalMedia.appending(
                LampMediaReference(id: "sun", type: .image, filename: file.lastPathComponent, mimeType: "image/jpeg"),
                to: nil)
            try await model.library.deleteEditableModule(id: module.id)
            var recovery: LampWritingRecovery?
            let result = try await model.saveHeldWriting(draft, heldAt: nil, onRecovery: { recovery = $0 },
                                                         mayPutBack: { true })
            guard case .saved(let saved, _) = result else { Issue.record("Missing draft"); return }
            #expect(saved.id != id && recovery?.writing == saved)
            #expect(try await model.library.personalDevotional(id: saved.id) == saved)
            let copied = file.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(saved.id).appendingPathComponent(file.lastPathComponent)
            #expect(try Data(contentsOf: copied) == Data([1, 2, 3]))
            #expect(saved.content == draft.content)
            #expect(LampMediaReference.list(fromJSON: saved.mediaJSON).map(\.id) == ["sun"])
            #expect(model.startedWritingMessage?.contains("pictures") == false)
        }
    }

    @Test func writingRecoveryKeepsBothTextsOnCollision() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString
            let saved = try await model.library.savePersonalDevotional(writing(module, id: id))
            try await model.library.deleteEditableModule(id: module.id)
            let mine = LampPersonalModule.writing
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: mine.id, moduleName: mine.name, title: "Mine", content: "Existing"))
            let result = try await model.saveHeldWriting(writing(module, id: id, text: "Local"),
                                                         heldAt: saved.lastModified, mayPutBack: { true })
            guard case .saved(let copy, _) = result else { Issue.record("Missing copy"); return }
            #expect(copy.id != id && copy.content == "Local")
            #expect(model.startedWritingMessage == "\(module.name) was deleted, so “Light” was saved in My Writing as a new item.")
            let next = LampDevotional(id: copy.id, moduleID: copy.moduleID, moduleName: copy.moduleName,
                                      title: copy.title, content: "Next edit")
            _ = try await model.saveHeldWriting(next, heldAt: copy.lastModified, mayPutBack: { true })
            #expect(try await model.library.personalDevotional(id: id)?.content == "Existing")
            #expect(try await model.library.personalDevotional(id: copy.id)?.content == "Next edit")
        }
    }

    @Test func onlyANeverStoredWritingCanDiscardAnEmptyRecovery() throws {
        #expect(try LibraryModel.emptyWritingRecovery(savedAt: nil) == .discarded)
        do {
            _ = try LibraryModel.emptyWritingRecovery(savedAt: Date(timeIntervalSince1970: 1))
            Issue.record("The editor must keep a held writing dirty")
        } catch LampLibraryError.invalidPersonalContent {}
        #expect(!WritingGoneElsewhereNotice.message(moduleGone: true).contains("a new item"))
    }

    @Test func aTimedOutWaitLeavesTheWriterAndDeferredSaveAlone() async throws {
        let writes = WritingEditorWrites()
        try #require(writes.beginStorage())
        #expect(!writes.beginSave())
        #expect(await writes.waitUntilIdle(for: .zero) == false)
        #expect(writes.storing)
        #expect(writes.finish())
        try #require(writes.beginSave())
        #expect(await writes.waitUntilIdle(for: .zero) == false)
        #expect(!writes.finish())
        #expect(await writes.waitUntilIdle(for: .zero))
    }

    @Test func writingSaveAndMediaStorageExcludeEachOther() throws {
        let writes = WritingEditorWrites()
        try #require(writes.beginSave())
        #expect(!writes.beginStorage())
        #expect(!writes.finish())
        try #require(writes.beginStorage())
        #expect(!writes.beginSave())
        #expect(!writes.beginStorage())
        #expect(writes.finish())
        #expect(writes.beginSave())
        #expect(!writes.finish())
        #expect(writes.beginStorage())
        #expect(!writes.finish())
    }

    @Test func writingEmptyDraftDoesNotRecordADeletion() async throws {
        try await withLibrary { model, _, _, module in
            try await model.library.deleteEditableModule(id: module.id)
            let ledger = try await model.library.personalDeletionLedger()
            let blank = LampDevotional(id: UUID().uuidString, moduleID: module.id, moduleName: module.name,
                                       title: "", content: " ")
            let result = try await model.saveHeldWriting(blank, heldAt: nil, mayPutBack: { true })
            #expect(result == .discarded)
            #expect(model.startedWritingMessage?.contains("discarded") == true)
            #expect(try await model.library.personalDeletionLedger() == ledger)
            #expect(try await model.library.personalDevotionals().isEmpty)
        }
    }

    @Test func writingFilterAndRestoredRequests() async throws {
        #expect(DevotionalsView.moduleFilterTitle == "Module")
        let old = try JSONDecoder().decode(DevotionalEditorRequest.self, from: Data(#"{"devotionalID":"old"}"#.utf8))
        #expect(old.moduleID == nil && old.devotionalID == "old")
        try await withLibrary { model, _, _, module in
            var draft = DevotionalEditorRequest()
            let personal = DevotionalEditorView(request: draft, model: model)
            draft.moduleID = module.id
            #expect(personal != DevotionalEditorView(request: draft, model: model))
            let decoded = try JSONDecoder().decode(DevotionalEditorRequest.self, from: JSONEncoder().encode(draft))
            #expect(decoded == draft)
        }
    }

    #if DEBUG
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"] != nil))
    func moduleWritingDrawsOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"])
        let out = path.isEmpty || path == "1"
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lamp-captures-\(UUID().uuidString)")
            : URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await withLibrary { model, defaults, _, module in
            _ = try await model.library.savePersonalDevotional(writing(module, id: UUID().uuidString))
            await model.refreshNow()
            let row = try #require(model.devotionals.first)
            let view = HStack(alignment: .top, spacing: 0) {
                DevotionalsView(requestedWriting: .constant(nil), requestedNewWriting: .constant(nil),
                                showImporter: {}, openReference: { _ in }, places: WritingPlaces(), listOnly: true)
                    .frame(width: 430)
                Divider()
                WritingModuleLine(name: row.moduleName).padding().frame(width: 320)
            }.environmentObject(model).defaultAppStorage(defaults)
            for dark in [false, true] {
                let url = out.appendingPathComponent("writing-\(dark ? "dark" : "light").png")
                try await capture(view, size: CGSize(width: 751, height: 340), dark: dark, to: url)
            }
        }
    }
    #endif
}

extension EditableModuleListsTests {
    @Test func createNeedsAName() {
        #expect(!LibraryModel.canNameModule(""))
        #expect(!LibraryModel.canNameModule(" \n\t"))
        #expect(LibraryModel.canNameModule(" Ruth "))
    }

    @Test func createUsesTheChosenKindAndMintsTheID() async throws {
        try await withLibrary { model, _, _, _ in
            try await model.createEditableModule(kind: .notes, name: " Ruth Study ", description: " Chapters ")
            try await model.createEditableModule(kind: .devotional, name: "Sunday Talks")
            let notes = try #require(model.editableNoteModules.first { $0.id == "ruth-study" })
            #expect(notes.name == "Ruth Study")
            #expect(notes.description == "Chapters")
            let writing = try #require(model.editableWritingModules.first { $0.id == "sunday-talks" })
            #expect(writing.name == "Sunday Talks")
            #expect(writing.description == nil)
        }
    }

    @Test func renameReachesRowsSearchAndExport() async throws {
        try await withLibrary { model, _, notes, module in
            _ = try await model.library.savePersonalDevotional(writing(module, id: UUID().uuidString))
            await model.refreshNow()
            try await model.renameEditableModule(notes, name: "Notebook")
            try await model.renameEditableModule(module, name: "Readings")
            #expect(model.devotionals.first?.editableWritingModuleName == "Readings")
            #expect(model.editableNoteModules.map(\.name) == ["Notebook"])
            #expect(model.editableWritingModules.map(\.name) == ["Readings"])
            let choices = UnifiedSearchView.moduleChoices(
                kind: nil, modules: [], hidden: [], editable: model.editableModules, translations: [], highlightSets: [])
            for (id, name) in [(notes.id, "Notebook"), (module.id, "Readings")] {
                let renamed = try #require(model.editableModules.first { $0.id == id })
                #expect(ModuleExportChoice.editable(renamed).name == name)
                #expect(choices.first { $0.id == id }?.name == name)
            }
        }
    }

    @Test func refusedNamesAndMissingModulesAreExplained() async throws {
        for error in [LampLibraryError.unsafeModuleIdentifier("raw"), .reservedModuleIdentifier("raw"),
                      .invalidPersonalContent("raw")] {
            #expect(LibraryModel.moduleFailure(error).localizedDescription == "Lamp can’t use that module name. Try another name.")
        }
        try await withLibrary { model, _, notes, _ in
            await #expect(throws: LampLibraryError.invalidPersonalContent("Enter a module name.")) {
                try await model.createEditableModule(kind: .notes, name: " ")
            }
            try await model.library.deleteEditableModule(id: notes.id)
            await #expect(throws: LampLibraryError.invalidPersonalContent("This module is no longer in your library.")) {
                try await model.renameEditableModule(notes, name: "Lost")
            }
        }
    }

    @Test func deletingNotesReloadsTheOpenChapter() async throws {
        try await withLibrary { model, _, notes, _ in
            _ = try await model.library.install(from: ModuleMediaFixture.translation(id: "ONE", in: root))
            await model.refreshNow()
            let reader = ReaderWorkspace()
            reader.startBlank(model: model)
            reader.becomeActive(in: model)
            reader.open(translationID: "ONE", book: 43, chapter: 1, verse: nil)
            for await loading in reader.$isLoadingChapter.values where !loading { break }
            try #require(model.hasOwnNote(for: reference))
            let deletion = try #require(try await model.deletionOfModule(notes))
            #expect(deletion.message.contains("all its notes"))
            try await model.deleteEditableModule(deletion)
            for await loading in reader.$isLoadingChapter.values where !loading { break }
            #expect(reader.chapter?.number == 1)
            #expect(reader.contents.editableNotesByReference.isEmpty)
            #expect(!model.hasOwnNote(for: reference))
            #expect(model.editableNoteModules.isEmpty)
            #expect(try await model.library.verseNotes(reference: reference, moduleID: notes.id).isEmpty)
        }
    }

    @Test func aNewWritingAfterConfirmationStopsDeletion() async throws {
        try await withLibrary { model, _, _, module in
            let deletion = try #require(try await model.deletionOfModule(module))
            #expect(deletion.message.hasPrefix("This deletes “\(module.name)”. Open writings in it close and are deleted with it."))
            let id = UUID().uuidString
            _ = try await model.library.savePersonalDevotional(writing(module, id: id))
            await #expect(throws: LampLibraryError.invalidPersonalContent(
                "The module changed. Review its contents and try again.")) {
                try await model.deleteEditableModule(deletion)
            }
            #expect(try await model.library.heldWriting(id: id) != nil)
        }
    }

    @Test func moduleDeleteWaitsForEveryEditor() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString, token = UUID()
            _ = try await model.library.savePersonalDevotional(writing(module, id: id))
            let deletion = try #require(try await model.deletionOfModule(module))
            OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token)
            defer { OpenWritingEditors.unregister(writingID: id, token: token) }
            model.deleteWaitsForEditors = .zero
            await #expect(throws: LibraryModel.WritingStillSaving.self) {
                try await model.deleteEditableModule(deletion)
            }
            #expect(!WritingChatTurns.isBarred(id))
            #expect(try await model.library.heldWriting(id: id) != nil)
        }
    }

    @Test func moduleDeleteBarsAllThenClosesDeletesSweepsAndRefreshes() async throws {
        try await withLibrary { model, _, _, module in
            let ids = [UUID().uuidString, UUID().uuidString]
            let token = UUID()
            let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
            for (index, id) in ids.enumerated() {
                _ = try await model.library.savePersonalDevotional(writing(module, id: id))
                var deck = LampPresentationDeck(title: "Talk \(index)", slides: [
                    .init(layout: .scripture, blocks: [.init(kind: .title, text: "Light")])
                ])
                deck.source = LampPresentationSource(kind: .devotional, id: id)
                let url = try store.save(deck)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                                      ofItemAtPath: url.path)
            }
            await model.refreshNow()
            let deletion = try #require(try await model.deletionOfModule(module))
            #expect(deletion.message.contains(module.name))
            #expect(deletion.message.contains("2 writings and 2 decks (Talk 0, Talk 1)"))
            #expect(deletion.message.contains("other synced devices"))
            for id in ids { OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token) }
            defer { for id in ids { OpenWritingEditors.unregister(writingID: id, token: token) } }
            var closed: [String] = []
            var closingIDs = Set<String>()
            var exits: [Task<Void, Error>] = []
            var refreshed = false
            let closing = model.writingsToClose.sink { id in
                #expect(ids.allSatisfy { WritingChatTurns.isBarred($0) })
                #expect((try? store.decks().count) == 2)
                guard closingIDs.insert(id).inserted else {
                    Issue.record("A second Delete asked the same editor to close again")
                    return
                }
                exits.append(Task<Void, Error> { () async throws -> Void in
                    defer { OpenWritingEditors.unregister(writingID: id, token: token) }
                    if id == ids.first {
                        #expect(model.isDeletingModule(module.id))
                        #expect(try await model.deletionOfModule(module) == nil)
                        // The first delete is waiting on this editor. A second
                        // request must return without waiting on it too.
                        model.deleteWaitsForEditors = .zero
                        try await model.deleteEditableModule(deletion)
                    }
                    // Check the stored row, not the model's yet-to-be-refreshed list.
                    #expect(try await model.library.heldWriting(id: id)?.moduleID == module.id)
                    #expect(ids.allSatisfy { WritingChatTurns.isBarred($0) })
                    closed.append(id)
                })
            }
            let listing = model.$editableModules.dropFirst().sink { listed in
                guard !listed.contains(where: { $0.id == module.id }) else { return }
                #expect(Set(closed) == Set(ids))
                // The sweep only removes decks after core records the writing deletions.
                #expect((try? store.decks().count) == 0)
                #expect(ids.allSatisfy { WritingChatTurns.isBarred($0) })
                refreshed = true
            }
            defer { closing.cancel(); listing.cancel() }
            try await model.deleteEditableModule(deletion)
            for exit in exits { try await exit.value }
            #expect(refreshed)
            #expect(model.devotionals.isEmpty)
            for id in ids {
                #expect(!WritingChatTurns.isBarred(id))
                #expect(try await model.library.heldWriting(id: id) == nil)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"] != nil))
    func moduleCommandsDrawOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"])
        let out = path.isEmpty || path == "1"
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lamp-captures-\(UUID().uuidString)")
            : URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await withLibrary { model, defaults, notes, _ in
            await model.refreshNow()
            let sync = LibrarySyncController(defaults: defaults, passwords: FakeSyncPasswords().seam)
            for dark in [false, true] {
                @MainActor func draw(_ view: some View, _ name: String, _ width: CGFloat, _ height: CGFloat) async throws {
                    let url = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    try await capture(view.environmentObject(model).defaultAppStorage(defaults),
                                      size: CGSize(width: width, height: height), dark: dark, to: url)
                }
                try await draw(EditableModuleSheet(.new(.notes)), "new-empty", 440, 210)
                try await draw(EditableModuleSheet(.new(.notes), name: "Ruth", details: "Notes on each chapter"),
                               "new-filled", 440, 210)
                try await draw(EditableModuleSheet(.rename(notes)), "rename", 440, 170)
                try await draw(InstalledModulesView(showImporter: {}).environmentObject(sync), "module-actions", 1050, 550)
            }
        }
    }
}

extension EditableModuleListsTests {
    @Test func localDeletionClosesDirtyNotesInEveryPaneAndIgnoresLateSaves() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let first = StudyPaneState(), second = StudyPaneState(), other = StudyPaneState()
            first.chooseNoteModule(notes.id, in: model)
            second.resolveNoteTarget(in: model)
            other.chooseNoteModule(LampPersonalModule.notes.id, in: model)
            let elsewhere = other.typeNote("Elsewhere", at: reference, in: model)
            let target = first.target(in: model)
            for pane in [first, second] {
                try #require(pane.target(in: model).id == notes.id)
                pane.typeNote("Typed", at: reference, in: model)
                pane.noteToCompose = reference
                pane.composingReference = reference
                pane.noteQuote = .init(reference: reference, text: "Unsaved")
            }
            let deletion = try #require(try await model.deletionOfModule(notes))
            #expect(deletion.message.contains("Open notes in it close and are deleted with it."))
            try await model.deleteEditableModule(deletion)
            for pane in [first, second] {
                #expect(pane.target(in: model).id == LampPersonalModule.notes.id)
                #expect(pane.unsavedNotes.isEmpty && !pane.holdsUnsavedNotes)
                #expect(pane.noteToCompose == nil && pane.composingReference == nil && pane.noteQuote == nil)
                try await pane.saveNote(in: model, to: target, reference: reference, title: nil,
                                        content: "Unsaved", verseReferences: [reference], footnotes: [])
                #expect(pane.noteNotice == nil)
            }
            #expect(other.noteDraft(on: reference, in: LampPersonalModule.notes.id) === elsewhere)
            #expect(elsewhere.hasUnsavedEdits)
            #expect(try await model.personalNote(for: reference) == nil)
            try await model.createEditableModule(kind: .notes, name: notes.name)
            try #require(model.editableNoteModules.first?.id == notes.id)
            try await first.saveNote(in: model, to: target, reference: reference, title: nil,
                                     content: "Old", verseReferences: [reference], footnotes: [])
            #expect(try await model.library.verseNotes(reference: reference, moduleID: notes.id).isEmpty)
        }
    }

    @Test func deletingAModuleDropsItsKeptDrafts() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            // Two verses no other test holds.
            let left = 43_020_030, mine = 43_020_031
            let pane = StudyPaneState()
            let kept = pane.typeNote("Mine", at: mine, in: model)
            pane.closeNoteDraft(kept)
            pane.showUnsavedNote(PersonalNoteDraft(reference: left, target: NoteTarget(notes.id, in: model)))
            let draft = pane.typeNote("Typed", at: left, in: model)
            pane.closeNoteDraft(draft)
            #expect(draft.target.id == notes.id)
            #expect(OpenNoteEditors.verses.isSuperset(of: [left, mine]))
            try await model.deleteEditableModule(try #require(try await model.deletionOfModule(notes)))
            #expect(pane.noteDraft(on: left, in: notes.id) == nil)
            #expect(!OpenNoteEditors.verses.contains(left))
            #expect(pane.noteDraft(on: mine, in: LampPersonalModule.notes.id) === kept)
            #expect(pane.unsavedNotes == [NoteDraftKey(mine, LampPersonalModule.notes.id)])
        }
    }

    @Test(arguments: ["deleted", "changed", "gone"])
    func theNoticeOfAModulesDeletionEndsWithIt(because: String) async throws {
        try await withLibrary { model, _, notes, _ in
            let old = try await model.library.createEditableModule(kind: .notes, name: "Questions")
            await model.refreshNow()
            let gone = NoteTarget(old.id, in: model)
            try await model.library.deleteEditableModule(id: old.id)
            // Both stay on My Notes, so neither closes with the module.
            let refused = StudyPaneState(), told = StudyPaneState()
            let group = model.editors(in: notes.id)
            let writing = UUID().uuidString, token = UUID()
            group.drafts.insert(LampExactID(writing))
            OpenWritingEditors.register(PaneVisibility(), writingID: writing, token: token)
            defer { OpenWritingEditors.unregister(writingID: writing, token: token) }
            model.deleteWaitsForEditors = .seconds(3_600)
            var meanwhile: Task<Void, Error>?
            let closing = model.writingsToClose.sink { _ in
                meanwhile = Task {
                    defer { OpenWritingEditors.unregister(writingID: writing, token: token) }
                    for pane in [refused, told] {
                        #expect(!pane.chooseNoteModule(notes.id, in: model))
                        #expect(pane.noteNotice == "“Gospel Study” is being deleted.")
                    }
                    // A later notice takes this one's place.
                    try await told.saveNote(in: model, to: gone, reference: reference, title: nil, content: "Typed",
                                            verseReferences: [reference], footnotes: [])
                    switch because {
                    case "changed": try await model.library.renameEditableModule(id: notes.id, name: "Gospels")
                    case "gone": try await model.library.deleteEditableModule(id: notes.id)
                    default: break
                    }
                }
            }
            defer { closing.cancel() }
            let deletion = try #require(try await model.deletionOfModule(notes))
            do {
                try await model.deleteEditableModule(deletion)
                #expect(because != "changed")
            } catch {
                #expect(because == "changed")
            }
            let work = try #require(meanwhile)
            try await work.value
            #expect(refused.noteNotice == nil)
            #expect(told.noteNotice == "Questions was deleted, so this note was saved in My Notes.")
        }
    }

    @Test(arguments: ["changed", "gone"])
    func aModuleDeletionThatStopsKeepsItsDrafts(because: String) async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            pane.chooseNoteModule(notes.id, in: model)
            let draft = pane.typeNote("Typed", at: reference, in: model)
            pane.closeNoteDraft(draft)
            let group = model.editors(in: notes.id)
            // An open editor in the group holds the deletion where saves are already shut out.
            let writing = UUID().uuidString, token = UUID()
            group.drafts.insert(LampExactID(writing))
            OpenWritingEditors.register(PaneVisibility(), writingID: writing, token: token)
            defer { OpenWritingEditors.unregister(writingID: writing, token: token) }
            model.deleteWaitsForEditors = .seconds(3_600)
            var meanwhile: Task<Void, Error>?
            let closing = model.writingsToClose.sink { _ in
                meanwhile = Task {
                    #expect(group.closedHere)
                    await draft.submit(studyPane: pane, model: model).value
                    #expect(draft.errorMessage == "“Gospel Study” is being deleted, so this note was not saved.")
                    // The way Read's Edit asks. Refused, it stays where it is.
                    #expect(!pane.chooseNoteModule(notes.id, in: model))
                    #expect(pane.noteNotice == "“Gospel Study” is being deleted.")
                    if because == "changed" {
                        try await model.library.renameEditableModule(id: notes.id, name: "Gospels")
                    } else {
                        try await model.library.deleteEditableModule(id: notes.id)
                    }
                    OpenWritingEditors.unregister(writingID: writing, token: token)
                }
            }
            defer { closing.cancel() }
            let deletion = try #require(try await model.deletionOfModule(notes))
            do {
                try await model.deleteEditableModule(deletion)
                #expect(because == "gone")
            } catch {
                #expect(because == "changed")
            }
            let work = try #require(meanwhile)
            try await work.value
            #expect(!group.closedHere)
            #expect(pane.target(in: model).id == notes.id)
            #expect(pane.noteDraft(on: reference, in: notes.id) === draft && OpenNoteEditors.verses.contains(reference))
            #expect(draft.current.content == "Typed" && draft.hasUnsavedEdits)
            await draft.submit(studyPane: pane, model: model).value
            let home = because == "changed" ? notes.id : LampPersonalModule.notes.id
            #expect(try await model.personalNote(for: reference, moduleID: home)?.content == "Typed")
        }
    }

    @Test func recoveringOneNoteKeepsAnotherUnsavedInTheMissingModule() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let pane = StudyPaneState()
            let personal = LampPersonalModule.notes.id
            pane.chooseNoteModule(notes.id, in: model)
            let first = pane.typeNote("First", at: reference, in: model)
            let second = pane.typeNote("Second", at: reference + 1, in: model)
            pane.closeNoteDraft(second)
            try await model.library.deleteEditableModule(id: notes.id)
            await model.refreshNow()
            await first.submit(studyPane: pane, model: model).value
            // Its words are in My Notes now. Saving them again here would add them twice.
            #expect(!first.isSavedNote && !first.hasUnsavedEdits)
            #expect(pane.target(in: model).id == notes.id)
            #expect(second.current.content == "Second")
            #expect(pane.unsavedNotes == [NoteDraftKey(reference + 1, notes.id)])
            await second.submit(studyPane: pane, model: model).value
            #expect(pane.target(in: model).id == personal)
            #expect(try await model.personalNote(for: reference)?.content == "First")
            #expect(try await model.personalNote(for: reference + 1)?.content == "Second")
            #expect(pane.noteDraft(on: reference + 1, in: notes.id) == nil)
        }
    }

    @Test func localDeletionClosesANeverSavedDraftAndBarsItsFirstSave() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString, token = UUID()
            let draft = writing(module, id: id)
            let group = model.editors(in: module.id)
            group.drafts.insert(LampExactID(id))
            OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token)
            defer { OpenWritingEditors.unregister(writingID: id, token: token) }
            let deletion = try #require(try await model.deletionOfModule(module))
            try #require(deletion.writingIDs.isEmpty)
            var closed = false
            let closing = model.writingsToClose.sink { requested in
                #expect(requested == id)
                #expect(model.isDeletingModule(module.id))
                #expect(WritingChatTurns.isBarred(id))
                #expect(group.closedHere)
                OpenWritingEditors.unregister(writingID: id, token: token)
                closed = true
            }
            defer { closing.cancel() }
            model.deleteWaitsForEditors = .zero
            try await model.deleteEditableModule(deletion)
            #expect(closed)
            #expect(!OpenWritingEditors.isOpen(id))
            #expect(!model.isDeletingModule(module.id))
            let outcome = try await model.saveHeldWriting(draft, heldAt: nil, draftEditors: group, mayPutBack: { true })
            #expect(outcome == .discarded)
            #expect(try await model.library.heldWriting(id: id) == nil)
            #expect(try await model.library.editableModule(id: module.id) == nil)
            try await model.deleteEditableModule(deletion)
            #expect(try await model.deletionOfModule(module) == nil)
        }
    }

    @Test func staleConfirmationLeavesTheEditorOpen() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString, token = UUID()
            _ = try await model.library.savePersonalDevotional(writing(module, id: id))
            let deletion = try #require(try await model.deletionOfModule(module))
            OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token)
            defer { OpenWritingEditors.unregister(writingID: id, token: token) }
            model.deleteWaitsForEditors = .zero
            let closing = model.writingsToClose.sink { _ in Issue.record("Closed before checking the confirmation") }
            defer { closing.cancel() }
            _ = try await model.library.savePersonalDevotional(writing(module, id: UUID().uuidString))
            await #expect(throws: LampLibraryError.invalidPersonalContent(
                "The module changed. Review its contents and try again.")) {
                try await model.deleteEditableModule(deletion)
            }
            #expect(!model.editors(in: module.id).closedHere)
        }
    }

    @Test func aDeckAddedDuringCloseStopsDeletionWithoutDecodingAgain() async throws {
        try await withLibrary { model, _, _, module in
            let id = UUID().uuidString, token = UUID()
            _ = try await model.library.savePersonalDevotional(writing(module, id: id))
            let reads = Locked(0)
            model.readModuleDecks = { store in
                #expect(!Thread.isMainThread)
                reads.mutate { $0 += 1 }
                return try store.decks()
            }
            let deletion = try #require(try await model.deletionOfModule(module))
            OpenWritingEditors.register(PaneVisibility(), writingID: id, token: token)
            defer { OpenWritingEditors.unregister(writingID: id, token: token) }
            model.deleteWaitsForEditors = .zero
            let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
            let closing = model.writingsToClose.sink { _ in
                var deck = LampPresentationDeck(title: "New", slides: [
                    .init(layout: .scripture, blocks: [.init(kind: .title, text: "Light")])
                ])
                deck.source = LampPresentationSource(kind: .devotional, id: id)
                do { _ = try store.save(deck) } catch { Issue.record(error) }
                OpenWritingEditors.unregister(writingID: id, token: token)
            }
            defer { closing.cancel() }
            await #expect(throws: LampLibraryError.invalidPersonalContent(
                "The module changed. Review its contents and try again.")) {
                try await model.deleteEditableModule(deletion)
            }
            #expect(reads.value == 1)
            #expect(try await model.library.heldWriting(id: id) != nil)
        }
    }

    @Test func failedRemovalRecordReportsLocalDeletion() async throws {
        try await withLibrary { model, _, notes, _ in
            await model.refreshNow()
            let deletion = try #require(try await model.deletionOfModule(notes))
            try FileManager.default.createDirectory(at: LampSyncRemovedModules.url(inLibraryAt: model.library.rootURL),
                                                    withIntermediateDirectories: false)
            await #expect(throws: LampLibraryError.invalidPersonalContent(
                "Deleted here, but Lamp couldn’t record the deletion for sync. Your other devices may still have the module.")) {
                try await model.deleteEditableModule(deletion)
            }
            #expect(try await model.library.editableModule(id: notes.id) == nil)
            #expect(model.editableNoteModules.isEmpty)
        }
    }

    @Test func duplicateNamesWarnButOnlyUnchangedOrEmptyNamesDisableSubmission() async throws {
        try await withLibrary { model, _, notes, writing in
            let new = EditableModuleRequest.new(.notes), rename = EditableModuleRequest.rename(notes)
            let installed = LampInstalledModule(id: "more", kind: .notes, name: "More")
            func warns(_ request: EditableModuleRequest, _ name: String) -> Bool {
                request.nameWarning(name, editable: [notes, writing], installed: [installed]) != nil
            }
            for request in [new, rename] {
                for name in [" my notes ", "My Writing", "My Highlights", "MORE"] {
                    #expect(warns(request, name))
                    #expect(request.canSubmit(name))
                }
                #expect(!warns(request, writing.name))
                #expect(!request.canSubmit(" "))
            }
            #expect(warns(new, notes.name))
            #expect(!warns(rename, notes.name))
            #expect(!rename.canSubmit(" \(notes.name) "))
            #expect(rename.canSubmit(notes.name.uppercased()))
        }
    }

    @Test func personalCardOwnsHoverAndDisablesBothActionMenus() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMac/Library/InstalledModulesView.swift")
        let view = try String(contentsOf: source, encoding: .utf8)
        let card = try #require(view.range(of: "private struct PersonalModuleCard"))
        #expect(!view[..<card.lowerBound].contains("hoveredPersonalCardID"))
        #expect(view[card.upperBound...].contains("@State private var hovered"))
        #expect(view[card.upperBound...].contains(".onHover"))
        #expect(view.components(separatedBy: ".disabled(model.isDeletingModule(module.id))").count == 3)
    }
}
