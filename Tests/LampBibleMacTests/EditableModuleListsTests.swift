import AppKit
import Combine
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

@MainActor
struct EditableModuleListsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "lamp.editable.\(UUID().uuidString)"
    private let reference = 43_001_001
    private let content = "Light shines in the darkness."

    private func withLibrary(
        personal: Bool = false,
        _ check: (LibraryModel, UserDefaults, LampEditableModule, LampEditableModule) async throws -> Void
    ) async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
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
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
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
                @MainActor func draw(_ view: some View, _ name: String, _ width: CGFloat, _ height: CGFloat) throws {
                    let url = out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    try capture(view.environmentObject(model).defaultAppStorage(defaults),
                                size: CGSize(width: width, height: height), dark: dark, to: url)
                }
                try draw(shelf, "personal", 960, 550)
                try draw(sheet, "export", 540, 440)
                try draw(search, "search", 1000, 570)
            }
        }
    }

    private func capture(_ view: some View, size: CGSize, dark: Bool, to url: URL) throws {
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
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        print(url.path)
    }
}
