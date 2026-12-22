import AppKit
import LampBibleMacSupport
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

private extension LampLibrary {
    /// Keeps every other call waiting until the release.
    func hold(until release: DispatchSemaphore, reached: @Sendable () -> Void) {
        reached()
        release.wait()
    }
}

extension StudyPaneState {
    /// A draft in the pane's chosen module, as an open editor holds one, with words typed in it.
    @discardableResult
    func typeNote(_ text: String, at reference: Int, in model: LibraryModel) -> PersonalNoteDraft {
        let draft = openNoteDraft(on: reference, in: target(in: model))
        if !draft.hasLoaded { draft.load(nil) }
        draft.current.content = text
        return draft
    }
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(5)))
struct NotesInspectorTests {
    private let six = 62_004_006, seven = 62_004_007, eight = 62_004_008
    private let mine = LampPersonalModule.notes.id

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

    private struct Shown {
        let host: NSView
        let reader: ReaderWorkspace
        let pane: StudyPaneState
        let model: LibraryModel
        let reloads: Reloads
        let opened: Opened
        let defaults: UserDefaults
    }

    private final class Opened { var references: [Int] = [] }

    private func withPane(
        editorOnly: Bool = false, dark: Bool = false, beforeShowing: (LampLibrary) -> Void = { _ in },
        _ check: (Shown) async throws -> Void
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
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        if editorOnly { reader.focusVerse(six) }
        let reloads = Reloads(), opened = Opened()
        let actions = ReaderReferenceActions(owner: ObjectIdentifier(opened), openInCurrent: { opened.references.append($0) },
                                             openInNewTab: { _ in })
        let view = editorOnly
            ? AnyView(ReloadingEditor(reloads: reloads, verse: verses[5], target: pane.target(in: model)))
            : AnyView(NotesInspectorView())
        let host = NSHostingView(rootView: view.environmentObject(model).environmentObject(reader)
            .environmentObject(link).environment(pane).environment(\.readerReferenceActions, actions)
            .background(Color(nsColor: .windowBackgroundColor)).defaultAppStorage(defaults))
        host.sizingOptions = []
        beforeShowing(model.library)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        try await check(Shown(host: host, reader: reader, pane: pane, model: model, reloads: reloads, opened: opened,
                              defaults: defaults))
    }

    /// Waits however long the machine takes: the suite's time limit is the
    /// only bound. Each pass lets the main queue run, then lays the view out.
    private func wait(_ host: NSView, until ready: () -> Bool) async throws {
        host.layoutSubtreeIfNeeded()
        while !ready() {
            try Task.checkCancellation()
            await turn()
            host.layoutSubtreeIfNeeded()
        }
    }

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    private func titles(in view: NSView) -> [String] {
        views(in: view).compactMap { $0 as? NSTextField }
            .filter { $0.stringValue.hasPrefix("Note ") && !$0.visibleRect.isEmpty }.map(\.stringValue)
    }

    private func titleField(in view: NSView) -> NSTextField? {
        views(in: view).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Title (optional)" }
    }

    private func page(in view: NSView) -> TipTapEditorCoordinator? {
        views(in: view).lazy.compactMap { ($0 as? TipTapWebView)?.page?.owner }.first
    }

    // SwiftUI's own text is not in views, so it is read as an assistive app
    // reads it. SwiftUI answers only once one has asked for its whole interface.
    private func withAssistiveReading(_ check: () async throws -> Void) async throws {
        let wanted = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApplication.shared.accessibilitySetValue(true, forAttribute: wanted)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: wanted) }
        try await check()
    }

    private func ask(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }

    private func elements(under element: NSObject) -> [NSObject] {
        (ask(element, "accessibilityChildren") as? [NSObject] ?? []).flatMap { [$0] + elements(under: $0) }
    }

    private func text(of element: NSObject) -> String {
        ["accessibilityLabel", "accessibilityValue"].compactMap { ask(element, $0) as? String }.joined(separator: " ")
    }

    private func words(in view: NSView) -> String { elements(under: view).map(text).joined(separator: "\n") }

    private func held() -> Set<Int> { OpenNoteEditors.verses.intersection([six, seven, eight]) }

    /// Opens a verse's editor and waits until its note is in it.
    private func open(_ verse: Int, _ shown: Shown) async throws -> PersonalNoteDraft {
        shown.reader.focusVerse(verse)
        try await wait(shown.host) { shown.pane.noteDraft(on: verse, in: mine)?.hasLoaded == true }
        return try #require(shown.pane.noteDraft(on: verse, in: mine))
    }

    @Test func theSelectedVerseShowsItsOwnEditor() async throws {
        try await withPane { shown in
            for verse in [six, seven, six, seven, eight, six, seven, six] {
                shown.reader.focusVerse(verse)
                let expected = verse == eight ? [] : ["Note \(verse % 1000)"]
                try await wait(shown.host) { titles(in: shown.host) == expected }
                #expect([six, seven, eight].filter { shown.pane.noteDraft(on: $0, in: mine) != nil }
                    == (verse == eight ? [] : [verse]), "Selected \(verse)")
            }
        }
    }

    @Test func onlyTheShownVerseIsHeld() async throws {
        try await withPane { shown in
            for verse in [six, seven, eight, six] {
                shown.reader.focusVerse(verse)
                let expected = verse == eight ? [] : ["Note \(verse % 1000)"]
                try await wait(shown.host) { titles(in: shown.host) == expected }
                #expect(held() == (verse == eight ? [] : [verse]), "Selected \(verse)")
            }
        }
    }

    @Test func returningToAnEditorWhoseLoadFinishedAwayShowsTheNote() async throws {
        try await withPane(editorOnly: true) { shown in
            // Keep this editor mounted. Move before the library read can return to the main actor.
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try #require(draft.isLoading)
            shown.reader.focusVerse(seven)
            try await wait(shown.host) { !draft.isLoading }
            shown.reader.focusVerse(six)
            shown.host.layoutSubtreeIfNeeded()
            #expect(shown.pane.noteDraft(on: six, in: mine) === draft)
            #expect(!draft.isLoading)
            #expect(draft.current.title == "Note 6")
        }
    }

    @Test func aReplacedLoadLeavesTheEditorWaitingForTheNewOne() async throws {
        // The library is held before the first load's read, and again between
        // it and the second's, so the first ends while the second still waits.
        let first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
        defer { first.signal(); second.signal() }
        try await withPane(editorOnly: true, beforeShowing: { holdNow($0, until: first) }) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine)), library = shown.model.library
            await turn()
            let (held, reached) = AsyncStream.makeStream(of: Void.self)
            Task(priority: .userInitiated) {
                await library.hold(until: second) { reached.finish() }
            }
            await turn()
            // A load clears the last error as it starts, then asks the library.
            draft.errorMessage = "Not started"
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.errorMessage == nil }
            first.signal()
            for await _ in held {}
            await turn()
            #expect(draft.isLoading && !draft.hasLoaded)
            #expect(titleField(in: shown.host)?.isEnabled == false)
            second.signal()
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.hasLoaded)
            #expect(draft.current.title == "Note 6")
        }
    }

    /// Holds the library before anything else can reach it.
    private func holdNow(_ library: LampLibrary, until release: DispatchSemaphore) {
        let reached = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { await library.hold(until: release) { reached.signal() } }
        reached.wait()
    }

    /// Lets the main queue run what is already waiting on it.
    private func turn() async {
        await withCheckedContinuation { turned in DispatchQueue.main.async { turned.resume() } }
    }

    @Test func nothingIsTypedBeforeTheFirstLoad() async throws {
        try await withPane(editorOnly: true) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try #require(draft.isLoading)
            #expect(try #require(titleField(in: shown.host)).isEnabled == false)
            #expect(try #require(page(in: shown.host)).viewMode == .read)
            try await wait(shown.host) { draft.hasLoaded && titleField(in: shown.host)?.isEnabled == true }
            #expect(page(in: shown.host)?.viewMode == .edit)
        }
    }

    @Test func typedWordsComeBackWithTheirVerse() async throws {
        try await withPane { shown in
            shown.reader.focusVerse(six)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 6"] }
            let field = try #require(titleField(in: shown.host))
            field.stringValue = "Note typed"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            page(in: shown.host)?.onContentChanged?("Typed")
            shown.reader.focusVerse(seven)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 7"] }
            shown.reader.focusVerse(six)
            try await wait(shown.host) { titles(in: shown.host).contains { $0 != "Note 7" } }
            #expect(titles(in: shown.host) == ["Note typed"])
            #expect(page(in: shown.host)?.currentText?() == "Typed")
        }
    }

    @Test func aVerseLeftUnsavedIsHeldUntilSavedOrReverted() async throws {
        try await withPane { shown in
            for ending in ["save", "revert"] {
                let draft = try await open(six, shown)
                draft.current.title = "Note to \(ending)"
                shown.reader.focusVerse(seven)
                try await wait(shown.host) { titles(in: shown.host) == ["Note 7"] }
                #expect(held() == [six, seven])
                #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)])
                if ending == "save" {
                    await draft.submit(verses: [six], studyPane: shown.pane, model: shown.model).value
                } else {
                    draft.revert()
                }
                #expect(held() == [seven], "After \(ending)")
                #expect(shown.pane.unsavedNotes.isEmpty && !shown.pane.holdsUnsavedNotes)
            }
        }
    }

    @Test func aLeftVerseCardSaysUnsaved() async throws {
        try await withAssistiveReading {
            try await withPane { shown in
                // A verse with no note of its own has no card until something is typed.
                // Both stand below the verse chosen next, so their cards stay in sight.
                for verse in [seven, eight] {
                    shown.pane.composingReference = verse
                    let draft = try await open(verse, shown)
                    #expect(!words(in: shown.host).contains("Unsaved"))
                    draft.current.content = "Love is from God"
                    shown.reader.focusVerse(six)
                    try await wait(shown.host) { words(in: shown.host).contains("Love is from God") }
                    let card = elements(under: shown.host).map(text).first { $0.contains("Love is from God") }
                    #expect(card?.contains("Unsaved") == true, "Verse \(verse)")
                    draft.revert()
                }
            }
        }
    }

    @Test func theUnsavedLineLeadsBackToItsVerse() async throws {
        try await withAssistiveReading {
            try await withPane { shown in
                func name(_ verse: Int) -> String { LampBibleReferenceFormatter.describeRange(from: verse, to: verse) }
                @MainActor func link(_ verse: Int) -> NSObject? {
                    elements(under: shown.host).first {
                        ask($0, "accessibilityRole") as? String == "AXButton" && text(of: $0) == name(verse)
                    }
                }
                let draft = try await open(six, shown)
                draft.current.content = "Typed"
                shown.reader.focusVerse(seven)
                try await wait(shown.host) { words(in: shown.host).contains("Unsaved:") }
                #expect(link(six) != nil && link(seven) == nil)
                let far = 62_005_002
                shown.pane.closeNoteDraft(shown.pane.typeNote("Later", at: far, in: shown.model))
                try await wait(shown.host) { link(far) != nil }
                try #require(link(far)).perform(NSSelectorFromString("accessibilityPerformPress"))
                #expect(shown.opened.references == [far])
                try #require(link(six)).perform(NSSelectorFromString("accessibilityPerformPress"))
                #expect(shown.reader.selectedVerseReference == six)
                // The open editor isn't named, and holds what was typed.
                try await wait(shown.host) { link(six) == nil }
                #expect(link(far) != nil && draft.current.content == "Typed")
            }
        }
    }

    @Test func aLoadKeepsWhatWasTyped() async throws {
        try await withAssistiveReading { try await withPane(editorOnly: true) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try await wait(shown.host) { draft.hasLoaded }
            draft.current.content = "Typed"
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.isLoading }
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.current.content == "Typed")
            #expect(draft.changedElsewhere && draft.hasUnsavedEdits)
            shown.host.layoutSubtreeIfNeeded()
            #expect(words(in: shown.host).contains("changed elsewhere"))
            draft.revert()
            #expect(draft.current.content == "From elsewhere" && !draft.changedElsewhere)
        } }
    }

    @Test func anUneditedDraftTakesTheStoredNoteAsRead() async throws {
        try await withPane(editorOnly: true) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try await wait(shown.host) { draft.hasLoaded }
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.isLoading }
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.current.content == "From elsewhere" && !draft.hasUnsavedEdits && !draft.changedElsewhere)
        }
    }

    @Test func theSameStoredNoteIsNotAChange() async throws {
        try await withPane { shown in
            let library = shown.model.library
            let footnote = LampVerseFootnote(id: "a", kind: nil, content: "Compare John 3.")
            func store(_ content: String) async throws -> LampVerseNote {
                try #require(try await library.setPersonalVerseNote(
                    reference: six, content: content, verseReferences: [six], footnotes: [footnote]))
            }
            let draft = PersonalNoteDraft(reference: six, target: NoteTarget(mine, in: shown.model))
            draft.load(try await store("Stored"))
            draft.current.content = "Typed"
            // Saved again unchanged, it differs only in its date.
            draft.take(try await store("Stored"), readAfter: draft.finishedWrites)
            #expect(!draft.changedElsewhere)
            #expect(draft.current.content == "Typed" && draft.saved.content == "Stored")
            // The other copy now says what was typed here.
            draft.take(try await store("Typed"), readAfter: draft.finishedWrites)
            #expect(!draft.changedElsewhere && !draft.hasUnsavedEdits)
        }
    }

    @Test func aReadOverlappingTheDraftsOwnSaveIsNotTaken() async throws {
        try await withPane { shown in
            let draft = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            let before = draft.finishedWrites
            let save = draft.submit(verses: [eight], studyPane: shown.pane, model: shown.model)
            draft.take(nil, readAfter: before)
            #expect(draft.current.content == "Typed")
            await save.value
            #expect(draft.saved.content == "Typed" && !draft.hasUnsavedEdits)
            // Read before the save and answered after it.
            draft.take(LampVerseNote(reference: eight, content: "Older"), readAfter: before)
            #expect(draft.current.content == "Typed" && draft.saved.content == "Typed")
        }
    }

    @Test func aSaveLandingAfterLeavingMarksTheDraftSaved() async throws {
        try await withPane { shown in
            let draft = try await open(six, shown)
            draft.current.content = "Typed"
            var answer: ((String) -> Void)?
            let save = draft.save(reading: { answer = $0 }, in: shown.reader, studyPane: shown.pane, model: shown.model)
            shown.reader.focusVerse(seven)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 7"] && answer != nil }
            #expect(held() == [six, seven])
            answer?("Typed to the end")
            await save.value
            #expect(draft.saved.content == "Typed to the end" && !draft.hasUnsavedEdits && !draft.isSaving)
            #expect(shown.pane.noteDraft(on: six, in: mine) == nil)
            #expect(held() == [seven])
            #expect(try await shown.model.personalNote(for: six)?.content == "Typed to the end")
        }
    }

    @Test func aSaveKeepsItsOwnChaptersVerses() async throws {
        try await withPane { shown in
            let draft = try await open(six, shown)
            draft.current.rangeEndVerse = 8
            var answer: ((String) -> Void)?
            let save = draft.save(reading: { answer = $0 }, in: shown.reader, studyPane: shown.pane, model: shown.model)
            shown.reader.openReference(62_005_001)
            #expect(shown.reader.chapter?.number != 4)
            try await wait(shown.host) { answer != nil }
            answer?("Typed")
            await save.value
            #expect(try await shown.model.personalNote(for: six)?.verseReferences == [six, seven, eight])
        }
    }

    @Test func aDraftBelongsToItsVerseAndModule() async throws {
        try await withPane { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            let here = shown.pane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
            let there = shown.pane.openNoteDraft(on: eight, in: NoteTarget(study.id, in: shown.model))
            let next = shown.pane.openNoteDraft(on: eight + 1, in: NoteTarget(mine, in: shown.model))
            for draft in [here, there, next] {
                #expect(shown.pane.noteDraft(on: draft.reference, in: draft.target.id) === draft)
                draft.load(nil)
            }
            there.current.content = "For the study"
            #expect(here.current.content.isEmpty && next.current.content.isEmpty)
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(eight, study.id)])
            await there.submit(verses: [eight], studyPane: shown.pane, model: shown.model).value
            #expect(try await shown.model.personalNote(for: eight, moduleID: study.id)?.content == "For the study")
            #expect(try await shown.model.personalNote(for: eight) == nil)
        }
    }

    @Test func aClosedPaneLetsItsDraftsAndVersesGo() async throws {
        try await withPane { shown in
            var pane: StudyPaneState? = StudyPaneState(defaults: shown.defaults, scrollDefaults: shown.defaults)
            weak var closed = pane
            let draft = try #require(pane).typeNote("Typed", at: eight, in: shown.model)
            #expect(held() == [eight])
            pane = nil
            // The page's callbacks can keep the draft itself a little longer.
            #expect(closed == nil)
            #expect(held().isEmpty)
            #expect(draft.current.content == "Typed")
        }
    }

    @Test(.timeLimit(.minutes(1))) func aClosedEditorsPageDoesNotKeepThePane() async throws {
        weak var closed: StudyPaneState?
        try await withPane { shown in
            closed = shown.pane
            let draft = try await open(six, shown)
            try await wait(shown.host) { page(in: shown.host)?.onFocusChanged != nil }
            draft.current.content = "Typed"
            #expect(held() == [six])
        }
        while closed != nil {
            try Task.checkCancellation()
            await turn()
        }
        #expect(held().isEmpty)
    }

    @Test func aReloadKeepsTypingThePageHasNotReported() async throws {
        try await withPane(editorOnly: true) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try await wait(shown.host) { draft.hasLoaded && page(in: shown.host)?.lastKnownMarkdown == "Body 6" }
            let editor = try #require(page(in: shown.host))
            try await wait(shown.host) { editor.hasLoadedContent && !editor.awaitingReadBack && editor.viewMode == .edit }
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            let web = try #require(editor.webView)
            let typed = try await web.evaluateJavaScript(
                "window.editorAPI.insertHorizontalRule(); window.editorAPI.getContent()") as? String
            try #require(typed?.contains("---") == true)
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.isLoading }
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.current.content == typed)
            #expect(draft.changedElsewhere && draft.saved.content == "From elsewhere")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_NOTE_DRAFT_CAPTURES"] != nil))
    func unsavedNotesDrawOffScreen() async throws {
        let out = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LAMP_NOTE_DRAFT_CAPTURES"]))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await withPane(dark: dark) { shown in
                let draft = try await open(seven, shown)
                draft.current.content = "Test the spirits, for love is known by what it confesses about the Son."
                shown.pane.closeNoteDraft(shown.pane.typeNote("Later", at: 62_005_002, in: shown.model))
                _ = try await open(six, shown)
                try await wait(shown.host) {
                    titles(in: shown.host) == ["Note 6"] && page(in: shown.host)?.webView?.isHidden == false
                }
                let rep = try #require(shown.host.bitmapImageRepForCachingDisplay(in: shown.host.bounds))
                shown.host.cacheDisplay(in: shown.host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: out.appendingPathComponent("unsaved-notes-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
