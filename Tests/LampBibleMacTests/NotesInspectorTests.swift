import AppKit
import LampBibleMacSupport
import LampCore
import SQLite3
import SwiftUI
import Testing
import WebKit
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
    let six = 62_004_006, seven = 62_004_007, eight = 62_004_008
    let mine = LampPersonalModule.notes.id

    @Observable final class Reloads {
        var token = UUID()
        /// False as when another tool or tab shows in the pane's place.
        var isShown = true
        /// The module `ReloadingEditor` writes in, where it isn't the pane's.
        var target: NoteTarget?
    }

    private struct Leavable<Content: View>: View {
        let reloads: Reloads
        @ViewBuilder let content: Content
        var body: some View { if reloads.isShown { content } }
    }

    /// Answers its own text's read-back at once, and any later read when told to.
    final class SlowPage: WKWebView {
        /// None is a page that can't say.
        var answers: [(String?) -> Void] = []
        /// Once set, any later read is answered with it at once.
        var holds: String?
        /// Typed since it was last read, so it refuses the text it is given in place of its own.
        var typedSince: String?
        /// Whether it takes the text it is given in place of its own.
        var takesText = false
        /// What it was given.
        var loaded = "As loaded"
        /// Kept here for a test, as its editor would keep it.
        var coordinator: TipTapEditorCoordinator?
        override func evaluateJavaScript(
            _ script: String, completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil
        ) {
            if script.contains("editorAPI.load(") {
                completionHandler?(loaded, nil)
            } else if script.contains("replaced: false"), let typedSince {
                completionHandler?(["replaced": false, "markdown": typedSince], nil)
            } else if script.contains("replaced: false"), takesText {
                completionHandler?(["replaced": true, "markdown": loaded], nil)
            } else if script.contains("editorAPI.getContent()") {
                if let holds { completionHandler?(holds, nil) } else { answers.append { completionHandler?($0, nil) } }
            } else {
                completionHandler?(nil, nil)
            }
        }
    }

    /// This test's own, so that holding a wait, or lengthening one, reaches no other test's.
    let reads = PageReleaseReads(), writes = LampPendingWrites()
    /// Holds a page's timers, and the giving up on one that doesn't answer.
    var pages: TipTapReviewMarksPageTests { TipTapReviewMarksPageTests(reads: reads) }

    private struct ReloadingEditor: View {
        let reloads: Reloads
        let verse: LampVerse
        let target: NoteTarget

        var body: some View {
            PersonalNoteEditor(reference: verse.id, verse: verse, target: reloads.target ?? target, editableNotes: [],
                               hasPersonalNote: true, installedNotes: [], reloadToken: reloads.token)
        }
    }

    struct Shown {
        let host: NSView
        let reader: ReaderWorkspace
        let pane: StudyPaneState
        let link: ReaderScrollLink
        let model: LibraryModel
        let reloads: Reloads
        let opened: Opened
        let defaults: UserDefaults
    }

    final class Opened { var references: [Int] = [] }

    /// Two reader tabs, the first in front with its study pane beside it, in
    /// the window that has the keys. ⌘W is answered as `LibraryRootView` does.
    @MainActor @Observable final class Tabs {
        @ObservationIgnored let pool: ReaderTabPool
        @ObservationIgnored private let test: NotesInspectorTests
        @ObservationIgnored var model: LibraryModel!
        let ids: [UUID]
        var closed: [UUID] = []
        /// The notes that kept the tab, a beep for each.
        var kept: [NoteDraftKey] = []
        var windowsClosed = 0
        @ObservationIgnored let host = CommandPaletteWindows.Host(kind: .library)
        @ObservationIgnored private var registry: CommandPaletteWindows.Registry?

        init(_ test: NotesInspectorTests) {
            self.test = test
            pool = test.tabPool()
            ids = [pool.currentID, UUID()]
        }

        func register(_ window: NSWindow) {
            registry = CommandPaletteWindows.Registry(
                keyWindow: { [weak window] in window }, windows: { [weak window] in [window].compactMap { $0 } },
                closeKeyWindow: { [unowned self] in windowsClosed += 1; return true }, beep: {}
            )
            registry?.register(host, in: window)
        }

        /// Its waits end only where the test runs what this returns.
        @discardableResult
        func pressCommandW() -> [() -> Void] {
            test.pages.holdingGiveUps(pressCommandWNow)
        }

        /// As above, its waits left to end by themselves or by the test.
        func pressCommandWNow() { registry?.closeTab() }

        /// As the window does, asked by ⌘W with one tab or from another place.
        func closeWindow() {
            _ = test.pages.holdingGiveUps(closeWindowNow)
        }

        func closeWindowNow() {
            if pool.canCloseWindow(model: model, closeLater: { self.windowsClosed += 1 }, keep: { tab, pane, note in
                pane.bringIntoView(note)
                self.kept.append(note)
                self.keptIn = tab
            }) { windowsClosed += 1 }
        }
        var keptIn: UUID?

        func closeInFront(_ chosen: UUID?) -> Bool {
            let id = chosen ?? pool.currentID
            let keep = { (pane: StudyPaneState, note: NoteDraftKey) in
                pane.bringIntoView(note)
                self.kept.append(note)
            }
            pool.closeKeepingNotes(id, model: model, close: { self.closed.append(id) }, keep: keep)
            return true
        }
    }

    private struct TabInFront: View {
        let tabs: Tabs
        let pane: StudyPaneState
        var body: some View {
            VStack(spacing: 0) {
                LibraryTabBar(
                    kind: .reader, items: tabs.ids.map { LibraryTabStripItem(id: $0, title: "1 John 4", isNamed: false) },
                    selectedID: tabs.ids[0], select: { _ in }, close: { _ in }, closeInFront: tabs.closeInFront,
                    duplicate: { _ in }, rename: { _, _ in }, move: { _, _ in }, clearNameTitle: "", newTabHelp: "", newTab: {}
                )
                if pane.isOpen {
                    ReaderSidebarContent(showsChat: pane.column == .chat) {
                        StudyInspectorView(isPresented: pane.column == .study, recordTypedQuery: {}, choosePin: {})
                    } chat: { Color.clear }
                }
            }
            .environment(\.commandHost, tabs.host)
        }
    }

    func tabPool() -> ReaderTabPool { ReaderTabPool(pendingWrites: writes, pageReads: reads) }

    func withPane(
        editorOnly: Bool = false, dark: Bool = false, tabs: Tabs? = nil, beforeShowing: (LampLibrary) async throws -> Void = { _ in },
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
        tabs?.model = model
        let pane = tabs?.pool.currentStudyPane ?? StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        (pane.pendingWrites, pane.pageReads) = (writes, reads)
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
            : tabs != nil ? AnyView(TabInFront(tabs: tabs!, pane: pane))
            : AnyView(Leavable(reloads: reloads) { NotesInspectorView() })
        let host = NSHostingView(rootView: view.environmentObject(model).environmentObject(reader)
            .environmentObject(link).environment(pane).environment(\.readerReferenceActions, actions)
            .background(Color(nsColor: .windowBackgroundColor)).defaultAppStorage(defaults))
        host.sizingOptions = []
        try await beforeShowing(model.library)
        window.contentView = host
        window.showOffScreen()
        host.layoutSubtreeIfNeeded()
        tabs?.register(window)
        try await check(Shown(host: host, reader: reader, pane: pane, link: link, model: model, reloads: reloads, opened: opened,
                              defaults: defaults))
    }

    /// Each pass lets the main queue run, then lays the view out. Counted in
    /// passes rather than seconds, so a slow machine gets longer. What never
    /// comes fails here, by the line that waited for it.
    func wait(
        _ host: NSView, at line: SourceLocation = #_sourceLocation, until ready: () -> Bool
    ) async throws {
        host.layoutSubtreeIfNeeded()
        var left = 500_000
        while left > 0, !ready() {
            left -= 1
            await turn()
            host.layoutSubtreeIfNeeded()
        }
        try #require(ready(), "It never came", sourceLocation: line)
    }

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    private func titles(in view: NSView) -> [String] {
        views(in: view).compactMap { $0 as? NSTextField }
            .filter { $0.stringValue.hasPrefix("Note ") && !$0.visibleRect.isEmpty }.map(\.stringValue)
    }

    private func titleField(in view: NSView) -> NSTextField? {
        views(in: view).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Title (optional)" }
    }

    func page(in view: NSView) -> TipTapEditorCoordinator? {
        views(in: view).lazy.compactMap { ($0 as? TipTapWebView)?.page?.owner }.first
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
    func open(_ verse: Int, _ shown: Shown) async throws -> PersonalNoteDraft {
        shown.reader.focusVerse(verse)
        try await wait(shown.host) { shown.pane.noteDraft(on: verse, in: mine)?.hasLoaded == true }
        return try #require(shown.pane.noteDraft(on: verse, in: mine))
    }

    /// Waits until the pages that showed these drafts have handed over their last words, or been given up on.
    private func pagesAnswer(_ shown: Shown, _ drafts: [PersonalNoteDraft]) async throws {
        try await wait(shown.host) { drafts.allSatisfy { !$0.isOnAPage && !isOwed($0) } }
    }

    private func isOwed(_ draft: PersonalNoteDraft) -> Bool { reads.isOwed(draft.pageKey) }

    /// Types in a verse's page, which is kept from reporting it. Its timers are let run by `pages.runHeldTimers`.
    private func typeUnreported(
        on verse: Int, _ shown: Shown
    ) async throws -> (draft: PersonalNoteDraft, page: WKWebView, text: String) {
        let (draft, web) = try await openPage(on: verse, shown)
        let text = await pages.evaluate(
            web, "window.editorAPI.insertHorizontalRule(); window.editorAPI.getContent()") as? String
        try #require(text?.contains("---") == true && !draft.hasUnsavedEdits)
        return (draft, web, try #require(text))
    }

    private func openPage(on verse: Int, _ shown: Shown) async throws -> (draft: PersonalNoteDraft, page: WKWebView) {
        shown.reader.focusVerse(verse)
        try await wait(shown.host) {
            guard let draft = shown.pane.noteDraft(on: verse, in: mine), let page = page(in: shown.host) else { return false }
            return draft.isOnAPage && page.hasLoadedContent && !page.awaitingReadBack && page.viewMode == .edit
                && page.lastKnownMarkdown == draft.current.content
        }
        let draft = try #require(shown.pane.noteDraft(on: verse, in: mine))
        let web = try #require(page(in: shown.host)?.webView)
        await pages.holdTimers(web)
        return (draft, web)
    }

    @Test func theSelectedVerseShowsItsOwnEditor() async throws {
        try await withPane { shown in
            for verse in [six, seven, six, seven, eight, six, seven, six] {
                let left = [six, seven].filter { $0 != verse }.compactMap { shown.pane.noteDraft(on: $0, in: mine) }
                shown.reader.focusVerse(verse)
                let expected = verse == eight ? [] : ["Note \(verse % 1000)"]
                try await wait(shown.host) { titles(in: shown.host) == expected }
                try await pagesAnswer(shown, left)
                #expect([six, seven, eight].filter { shown.pane.noteDraft(on: $0, in: mine) != nil }
                    == (verse == eight ? [] : [verse]), "Selected \(verse)")
            }
        }
    }

    @Test func onlyTheShownVerseIsHeld() async throws {
        try await withPane { shown in
            for verse in [six, seven, eight, six] {
                let left = [six, seven].filter { $0 != verse }.compactMap { shown.pane.noteDraft(on: $0, in: mine) }
                shown.reader.focusVerse(verse)
                let expected = verse == eight ? [] : ["Note \(verse % 1000)"]
                try await wait(shown.host) { titles(in: shown.host) == expected }
                try await pagesAnswer(shown, left)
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
    func holdNow(_ library: LampLibrary, until release: DispatchSemaphore) {
        let reached = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { await library.hold(until: release) { reached.signal() } }
        #expect(reached.wait(timeout: .now() + 60) == .success, "The library was never held")
    }

    /// Lets the main queue run what is already waiting on it.
    func turn() async {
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
                try await pagesAnswer(shown, [draft])
                #expect(held() == [six, seven])
                #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)])
                if ending == "save" {
                    await draft.submit(studyPane: shown.pane, model: shown.model).value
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

    /// Writes the library's file directly, dated as the statement says.
    private func writeRow(_ sql: String, _ shown: Shown) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = shown.model.library.rootURL.appendingPathComponent("UserData.sqlite").path
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        // The library may be part way through a write of its own.
        sqlite3_busy_timeout(db, 60_000)
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    /// The open editor of verse six, in My Notes or a module of the reader's own, its page ready to write in.
    private func openEditor(
        inAModule: Bool, _ shown: Shown
    ) async throws -> (draft: PersonalNoteDraft, page: WKWebView, module: String) {
        var module = mine
        if inAModule {
            module = try await shown.model.library.createEditableModule(kind: .notes, name: "Study").id
            await shown.model.refreshNow()
            try await shown.model.savePersonalNote(reference: six, moduleID: module, title: "Note 6", content: "Body 6",
                                                   verseReferences: [six], footnotes: [])
            shown.reloads.target = NoteTarget(module, in: shown.model)
        }
        try await wait(shown.host) {
            guard let draft = shown.pane.noteDraft(on: six, in: module), let page = page(in: shown.host) else { return false }
            return draft.isOnAPage && !draft.isLoading && page.documentKey == draft.pageKey && page.hasLoadedContent
                && !page.awaitingReadBack && page.viewMode == .edit && page.lastKnownMarkdown == "Body 6"
        }
        let web = try #require(page(in: shown.host)?.webView)
        await pages.holdTimers(web)
        return (try #require(shown.pane.noteDraft(on: six, in: module)), web, module)
    }

    /// Lets a read of the note that was started, if any was, come to its end.
    private func settle(_ web: WKWebView, _ shown: Shown) async throws {
        for _ in 0..<5 {
            for _ in 0..<10 {
                shown.host.layoutSubtreeIfNeeded()
                await turn()
            }
            _ = try await shown.model.personalNote(for: six)
            await pages.pageHasAnswered(web)
        }
    }

    /// Tells the editor that some note changed, and holds the library while it looks whether its own did.
    private func looksAgainUnseen(_ draft: PersonalNoteDraft, _ web: WKWebView, _ shown: Shown) async throws -> Bool {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        holdNow(shown.model.library, until: release)
        shown.model.notesAndHighlightsChanged.send()
        for _ in 0..<20 {
            shown.host.layoutSubtreeIfNeeded()
            await turn()
        }
        let isUnseen = !draft.isLoading
        release.signal()
        try await settle(web, shown)
        return isUnseen
    }

    /// No reader is active, as for a window behind another, so nothing lists
    /// the chapter's notes again: what a sync pass ends with reaches the editor.
    @Test(arguments: [false, true])
    func anOpenUneditedNoteShowsAChangeMadeElsewhere(inAModule: Bool) async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, module) = try await openEditor(inAModule: inAModule, shown)
            let editor = draft.editorID, page = page(in: shown.host), library = shown.model.library
            for (change, text) in [("changed", "From elsewhere"), ("in the same second", "At once"), ("deleted", ""),
                                   ("added", "Begun elsewhere")] {
                if change == "in the same second" {
                    writeRow("UPDATE personal_notes SET content = '\(text)' WHERE module_id = '\(module)' AND verse_id = \(six)", shown)
                } else {
                    try await library.setPersonalVerseNote(reference: six, moduleID: module, content: text)
                }
                await shown.model.refresh(quiet: true).value
                try await wait(shown.host) { !draft.isLoading && draft.saved.content == text }
                #expect(draft.current.content == text && !draft.hasUnsavedEdits && !draft.changedElsewhere, "\(change)")
                #expect(draft.isSavedNote == !text.isEmpty, "\(change)")
                await pages.pageHasAnswered(web)
                #expect(await pages.evaluate(web, "window.editorAPI.getContent()") as? String == text, "\(change)")
            }
            // What is saved now is over the note that was shown.
            draft.current.content = "Begun elsewhere, and added to"
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await shown.model.personalNote(for: six, moduleID: module)?.content == "Begun elsewhere, and added to")
            #expect(draft.editorID == editor && self.page(in: shown.host) === page)
            await pages.runHeldTimers(web)
        }
    }

    @Test(arguments: [false, true])
    func aChangeMadeElsewhereWhileTypingIsSaid(inAModule: Bool) async throws {
        try await withAssistiveReading { try await withPane(editorOnly: true) { shown in
            let (draft, web, module) = try await openEditor(inAModule: inAModule, shown)
            let editor = draft.editorID
            // The page hasn't reported it.
            let typed = await pages.evaluate(
                web, "window.editorAPI.insertHorizontalRule(); window.editorAPI.getContent()") as? String
            try #require(typed?.contains("---") == true && !draft.hasUnsavedEdits)
            for text in ["From elsewhere", ""] {
                try await shown.model.library.setPersonalVerseNote(reference: six, moduleID: module, content: text)
                await shown.model.refresh(quiet: true).value
                try await wait(shown.host) { !draft.isLoading && draft.saved.content == text }
                #expect(draft.current.content == typed && draft.changedElsewhere && draft.hasUnsavedEdits)
                shown.host.layoutSubtreeIfNeeded()
                #expect(words(in: shown.host).contains("changed elsewhere"))
                #expect(draft.editorID == editor)
            }
            await pages.runHeldTimers(web)
        } }
    }

    /// Each of the editor's own writes is heard of as any other's is.
    @Test(arguments: [false, true])
    func theEditorsOwnWritesAreNoChangeMadeElsewhere(inAModule: Bool) async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, module) = try await openEditor(inAModule: inAModule, shown)
            let editor = draft.editorID, page = page(in: shown.host)
            let typed = try #require(await pages.evaluate(
                web, "window.editorAPI.insertHorizontalRule(); window.editorAPI.getContent()") as? String)
            for unasked in [false, true] {
                draft.current.title = unasked ? "Saved by Lamp" : "Saved"
                await draft.submit(studyPane: shown.pane, model: shown.model, unasked: unasked).value
                #expect(try await looksAgainUnseen(draft, web, shown))
                #expect(!draft.changedElsewhere && !draft.hasUnsavedEdits && draft.current.content == "Body 6")
                #expect(await pages.evaluate(web, "window.editorAPI.getContent()") as? String == typed)
            }
            // Nor is a note on another verse.
            try await shown.model.savePersonalNote(reference: eight, title: nil, content: "Another", verseReferences: [eight],
                                                   footnotes: [])
            #expect(try await looksAgainUnseen(draft, web, shown))
            try #require(self.page(in: shown.host)).flush {}
            try await wait(shown.host) { draft.current.content == typed }
            #expect(draft.hasUnsavedEdits && !draft.changedElsewhere)
            #expect(draft.editorID == editor && self.page(in: shown.host) === page)
            await pages.runHeldTimers(web)
            draft.revert()
            #expect(try await looksAgainUnseen(draft, web, shown))
            #expect(!draft.hasUnsavedEdits && !draft.changedElsewhere && draft.editorID == editor)

            await NoteDeletion(reference: six, target: draft.target, draft: draft).confirm(in: shown.model)?.value
            let emptied = draft.editorID
            try #require(emptied != editor)
            #expect(try await looksAgainUnseen(draft, web, shown))
            #expect(draft.editorID == emptied && !draft.changedElsewhere && !draft.hasUnsavedEdits)
            #expect(try await shown.model.personalNote(for: six, moduleID: module) == nil)
        }
    }

    @Test func aChangeThatFollowsASaveBeforeItEndsIsTaken() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            var wasSaving: Bool?
            // The model tells of the save once it is stored, before the draft hears that it was.
            let told = shown.model.notesAndHighlightsChanged.sink {
                guard wasSaving == nil else { return }
                wasSaving = draft.isSaving
                writeRow("""
                    UPDATE personal_notes SET content = 'From elsewhere', last_modified = last_modified + 1
                    WHERE module_id = 'personal-notes' AND verse_id = \(six)
                    """, shown)
            }
            defer { told.cancel() }
            draft.current.content = "Typed"
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(wasSaving == true)
            try await wait(shown.host) { !draft.isLoading && draft.saved.content == "From elsewhere" }
            #expect(draft.current.content == "From elsewhere" && !draft.hasUnsavedEdits)
            await pages.runHeldTimers(web)
        }
    }

    /// The words are then recovered in My Notes by their save, over the note they were begun from.
    @Test func aNoteWhoseModuleWasDeletedElsewhereIsNotSaidToHaveChanged() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, module) = try await openEditor(inAModule: true, shown)
            draft.current.content = "Typed"
            try await shown.model.library.deleteEditableModule(id: module)
            await shown.model.refresh(quiet: true).value
            try await settle(web, shown)
            #expect(draft.current.content == "Typed" && draft.saved.content == "Body 6" && !draft.changedElsewhere)
            await pages.runHeldTimers(web)
        }
    }

    @Test func anImportedNoteReachesItsOpenEditor() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            try await shown.model.library.setPersonalVerseNote(reference: six, content: "From a file")
            shown.model.reloadCurrentChapterStudyData()
            try await wait(shown.host) { !draft.isLoading && draft.current.content == "From a file" }
            #expect(!draft.hasUnsavedEdits)
            await pages.runHeldTimers(web)
        }
    }

    /// A save tells the other windows of itself some time after it is stored.
    /// Here sync stores a newer version in between.
    @Test(arguments: ["", "Saved", "Mine"], [true, false])
    func aSaveToldOfLateDoesNotHideANewerNote(typed: String, isOpen: Bool) async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            // The save is this editor's, or that of a note left in another window.
            let window = StudyPaneState(), target = NoteTarget(mine, in: shown.model)
            let left = window.openNoteDraft(on: six, in: target)
            left.load(try await shown.model.personalNote(for: six))
            let (saver, told) = isOpen ? (left, draft) : (draft, left)
            let pane: StudyPaneState = isOpen ? window : shown.pane
            if !typed.isEmpty { told.current.content = typed }
            saver.current.content = "Saved"
            // Its verse was left. A draft with nothing unsaved goes with its editor.
            if left.hasUnsavedEdits { window.closeNoteDraft(left) }
            try #require(window.noteDraft(on: six, in: mine) === left)
            var isStored = false
            let change = shown.model.notesAndHighlightsChanged.sink {
                guard !isStored else { return }
                isStored = true
                writeRow("""
                    UPDATE personal_notes SET content = 'From elsewhere', last_modified = last_modified + 1
                    WHERE module_id = 'personal-notes' AND verse_id = \(six)
                    """, shown)
            }
            defer { change.cancel() }
            await saver.submit(studyPane: pane, model: shown.model).value
            #expect(isStored)
            try await settle(web, shown)
            try await wait(shown.host) { !draft.isLoading && !told.owesWords }
            #expect(told.saved.content == "From elsewhere")
            #expect(told.current.content == (typed.isEmpty ? "From elsewhere" : typed))
            #expect(told.hasUnsavedEdits == !typed.isEmpty && told.changedElsewhere == !typed.isEmpty)
            await pages.runHeldTimers(web)
        }
    }

    /// Unsaved words the same as those saved aren't taken for stored unless they are seen to be.
    @Test func aSaveThatCannotBeReadBackLeavesOtherWordsUnsaved() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            let window = StudyPaneState(), left = window.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            left.load(try await shown.model.personalNote(for: six))
            left.current.content = "Saved"
            window.closeNoteDraft(left)
            draft.current.content = "Saved"
            var isStored = false
            let change = shown.model.notesAndHighlightsChanged.sink {
                guard !isStored else { return }
                isStored = true
                // A table that was only missing would be made again.
                writeRow("""
                    ALTER TABLE personal_notes RENAME TO unreadable; CREATE VIEW personal_notes AS SELECT * FROM missing
                    """, shown)
            }
            defer { change.cancel() }
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(isStored && draft.saveError == nil)
            await #expect(throws: (any Error).self) { try await shown.model.personalNote(for: six) }
            #expect(left.hasUnsavedEdits && left.saved.content == "Body 6")
            writeRow("DROP VIEW personal_notes; ALTER TABLE unreadable RENAME TO personal_notes", shown)
            try await settle(web, shown)
            await pages.runHeldTimers(web)
        }
    }

    /// Each file is stored as it is read, so the ones before a failure are in.
    @Test func aNoteFromAnImportThatThenFailedReachesItsOpenEditor() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let elsewhere = LampLibrary(rootURL: root.appendingPathComponent("Library"))
            try await elsewhere.saveVerseNote(
                LampVerseNote(id: "personal-notes:\(six)", reference: six, content: "From a file",
                              lastModified: Date().addingTimeInterval(60)),
                preserveLastModified: true)
            let good = root.appendingPathComponent("notes.lamp"), bad = root.appendingPathComponent("bad.lamp")
            _ = try await elsewhere.exportPersonalModule(.notes, format: .lamp, to: good)
            try Data("not a module".utf8).write(to: bad)
            shown.model.importPersonalStudyData([good, bad])
            try await wait(shown.host) { !shown.model.isImportingStudyData }
            #expect(shown.model.errorMessage != nil)
            try #require(try await shown.model.personalNote(for: six)?.content == "From a file")
            try await wait(shown.host) { !draft.isLoading && draft.current.content == "From a file" }
            #expect(!draft.hasUnsavedEdits)
            await pages.runHeldTimers(web)
        }
    }

    /// The question stays up while sync brings in another note, whether or not the editor has heard of it.
    @Test(arguments: [false, true])
    func aNoteChangedWhileItsDeletionIsAskedAboutIsShownInstead(isHeardOf: Bool) async throws {
        try await withAssistiveReading { try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await openEditor(inAModule: false, shown)
            let deletion = NoteDeletion(reference: six, target: draft.target, draft: draft)
            @MainActor func ask() async throws {
                draft.requestDeletion()
                try await wait(shown.host) { shown.host.window?.attachedSheet != nil }
            }
            /// As its button does: the question closes, and the deletion begins.
            @MainActor func answer() async throws {
                draft.confirmingDeletion = false
                await (try #require(deletion.confirm(in: shown.model))).value
                try await wait(shown.host) { shown.host.window?.attachedSheet == nil }
            }
            try await ask()
            try await shown.model.library.setPersonalVerseNote(reference: six, content: "From elsewhere")
            if isHeardOf {
                await shown.model.refresh(quiet: true).value
                try await wait(shown.host) { !draft.isLoading && draft.current.content == "From elsewhere" }
            }
            try await answer()
            #expect(try await shown.model.personalNote(for: six)?.content == "From elsewhere")
            try await wait(shown.host) { !draft.isLoading && draft.current.content == "From elsewhere" }
            try await settle(web, shown)
            #expect(words(in: shown.host).contains("was changed elsewhere, so it was not deleted."))
            // Asked again, it is about the note now shown.
            try await ask()
            try await answer()
            #expect(try await shown.model.personalNote(for: six) == nil)
            #expect(draft.errorMessage == nil && !draft.isSavedNote)
            await pages.runHeldTimers(web)
        } }
    }

    @Test func theSameStoredNoteIsNotAChange() async throws {
        try await withPane { shown in
            let library = shown.model.library
            let footnote = LampVerseFootnote(id: "a", kind: nil, content: "Compare John 3.")
            func store(_ content: String) async throws -> LampVerseNote {
                try #require(try await library.setPersonalVerseNote(
                    reference: six, content: content, verseReferences: [six], footnotes: [footnote]))
            }
            let draft = PersonalNoteDraft(reference: six, target: NoteTarget(mine, in: shown.model), reads: reads)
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
            let save = draft.submit(studyPane: shown.pane, model: shown.model)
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
            var answer: (() -> Void)?
            let save = draft.save(reading: { answer = $0 }, studyPane: shown.pane, model: shown.model)
            shown.reader.focusVerse(seven)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 7"] && answer != nil }
            #expect(held() == [six, seven])
            draft.current.content = "Typed to the end"
            answer?()
            await save.value
            try await pagesAnswer(shown, [draft])
            #expect(draft.saved.content == "Typed to the end" && !draft.hasUnsavedEdits && !draft.isSaving)
            #expect(shown.pane.noteDraft(on: six, in: mine) == nil)
            #expect(held() == [seven])
            #expect(try await shown.model.personalNote(for: six)?.content == "Typed to the end")
        }
    }

    @Test func aSaveKeepsItsOwnChaptersVerses() async throws {
        try await withPane { shown in
            let draft = try await open(six, shown)
            draft.cover(through: 8, in: try #require(shown.reader.chapter))
            var answer: (() -> Void)?
            let save = draft.save(reading: { answer = $0 }, studyPane: shown.pane, model: shown.model)
            shown.reader.openReference(62_005_001)
            #expect(shown.reader.chapter?.number != 4)
            try await wait(shown.host) { answer != nil }
            draft.current.content = "Typed"
            answer?()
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
            await there.submit(studyPane: shown.pane, model: shown.model).value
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
        weak var editor: TipTapEditorCoordinator?
        try await withPane { shown in
            closed = shown.pane
            let draft = try await open(six, shown)
            try await wait(shown.host) { page(in: shown.host)?.onFocusChanged != nil }
            editor = page(in: shown.host)
            draft.current.content = "Typed"
            #expect(held() == [six])
        }
        while closed != nil || editor != nil {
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

    @Test(arguments: ["verse", "chapter", "tool or tab"])
    func aNotePageLetGoHandsItsLastWordsToTheDraft(leaving: String) async throws {
        try await withPane { shown in
            let (draft, web, typed) = try await typeUnreported(on: six, shown)
            let giveUps = pages.holdingGiveUps {
                switch leaving {
                case "verse": shown.reader.focusVerse(seven)
                case "chapter": shown.reader.openReference(62_005_001)
                default: shown.reloads.isShown = false
                }
                shown.host.layoutSubtreeIfNeeded()
            }
            try await pagesAnswer(shown, [draft])
            #expect(draft.current.content == typed)
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)] && held().contains(six))
            #expect(shown.pane.noteDraft(on: six, in: mine) === draft)
            #expect(try await shown.model.personalNote(for: six)?.content == "Body 6")
            if leaving == "verse" {
                #expect(try await open(seven, shown).current.content == "Body 7")
            }
            for giveUp in giveUps { giveUp() }
            await pages.runHeldTimers(web)
            #expect(draft.current.content == typed)
        }
    }

    @Test func aDraftWaitingOnItsPageIsKept() async throws {
        try await withPane { shown in
            let (draft, web, typed) = try await typeUnreported(on: six, shown)
            let giveUps = pages.holdingGiveUps {
                shown.reader.focusVerse(seven)
                shown.host.layoutSubtreeIfNeeded()
            }
            try #require(isOwed(draft))
            #expect(!draft.hasUnsavedEdits)
            #expect(shown.pane.holdsUnsavedNotes && held() == [six, seven])
            try #require(shown.pane.noteDraft(on: six, in: mine) === draft)
            // Back before the page has answered, the verse has the same draft.
            shown.reader.focusVerse(six)
            shown.host.layoutSubtreeIfNeeded()
            #expect(shown.pane.noteDraft(on: six, in: mine) === draft)
            try await wait(shown.host) { page(in: shown.host)?.lastKnownMarkdown == typed && !isOwed(draft) }
            #expect(draft.current.content == typed)
            for giveUp in giveUps { giveUp() }
            await pages.runHeldTimers(web)
        }
    }

    @Test(arguments: ["never answers", "can't be read"])
    func aPageThatHasNoAnswerLetsItsVerseGo(page: String) async throws {
        try await withPane { shown in
            let (draft, web, _) = try await typeUnreported(on: six, shown)
            @MainActor func leave() {
                shown.reader.focusVerse(seven)
                shown.host.layoutSubtreeIfNeeded()
            }
            if page == "never answers" {
                // Every wait ends before any answer can come.
                pages.givingUpAtOnce { leave() }
            } else {
                _ = await pages.evaluate(web, "window.editorAPI.getContent = () => { throw new Error('gone'); }; true")
                leave()
            }
            try await pagesAnswer(shown, [draft])
            await pages.pageHasAnswered(web)
            #expect(shown.pane.noteDraft(on: six, in: mine) == nil)
            #expect(held() == [seven])
            #expect(draft.current.content == "Body 6" && !draft.hasUnsavedEdits)
            #expect(try await shown.model.personalNote(for: six)?.content == "Body 6")
        }
    }

    @Test func aReloadWaitsForThePageLetGo() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web, _) = try await typeUnreported(on: six, shown)
            await pages.runHeldTimers(web)
            draft.revert()
            try await wait(shown.host) { page(in: shown.host)?.lastKnownMarkdown == "Body 6" }
            // Stands for the read of a page this verse was just left with.
            let key = draft.pageKey
            var read = UUID()
            _ = pages.holdingGiveUps { read = reads.begin(key) }
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            draft.errorMessage = "Not started"
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.errorMessage == nil }
            // Time enough for a load that didn't wait: the library, then two answers from the page.
            _ = try await shown.model.personalNote(for: six)
            for _ in 0..<3 {
                await turn()
                await pages.pageHasAnswered(web)
            }
            #expect(draft.isLoading && draft.current.content == "Body 6")
            draft.current.content = "Last words"
            reads.end(key, read)
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.current.content == "Last words")
            #expect(draft.changedElsewhere && draft.saved.content == "From elsewhere")
        }
    }

    /// The page is given another spelling as any other change, and hands it
    /// back as it was: a note only looked at isn't an edited one.
    @Test func aRespelledNoteReachesItsPageAndStaysUnedited() async throws {
        try await withPane(editorOnly: true) { shown in
            let (draft, web) = try await openPage(on: six, shown)
            for text in ["Caf\u{e9}", "Cafe\u{301}"] {
                try await shown.model.library.setPersonalVerseNote(reference: six, title: text, content: text)
                shown.reloads.token = UUID()
                try await wait(shown.host) { draft.isLoading }
                try await wait(shown.host) { !draft.isLoading }
                await pages.pageHasAnswered(web)
                let onPage = await pages.evaluate(web, "window.editorAPI.getContent()") as? String
                #expect(onPage.map { Array($0.utf8) } == Array(text.utf8))
                let title = try #require(titleField(in: shown.host))
                shown.host.window?.makeFirstResponder(title)
                shown.host.window?.makeFirstResponder(nil)
                var isRead = false
                try #require(page(in: shown.host)).flush { isRead = true }
                try await wait(shown.host) { isRead }
                #expect(!draft.hasUnsavedEdits && Array(draft.current.title.utf8) == Array(text.utf8))
                // As the field has it once something is typed and taken out again.
                draft.titleField = "Caf\u{e9}s"
                #expect(draft.hasUnsavedEdits)
                draft.titleField = "Caf\u{e9}"
                #expect(!draft.hasUnsavedEdits)
            }
            await pages.runHeldTimers(web)
        }
    }

    @Test func aKeystrokeAfterAReloadsReadIsKept() async throws {
        try await withPane(editorOnly: true) { shown in
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try await wait(shown.host) {
                guard let page = page(in: shown.host) else { return false }
                return draft.isOnAPage && page.lastKnownMarkdown == "Body 6" && page.hasLoadedContent
                    && !page.awaitingReadBack && page.viewMode == .edit
            }
            let web = try #require(page(in: shown.host)?.webView)
            await pages.holdTimers(web)
            // Typed as the page's next read is answered, too late to be in it.
            _ = await pages.evaluate(web, """
                (() => {
                  const read = window.editorAPI.getContent;
                  window.editorAPI.getContent = function () {
                    const held = read();
                    window.editorAPI.getContent = read;
                    window.editorAPI.insertHorizontalRule();
                    return held;
                  };
                  return true;
                })()
                """)
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Theirs", content: "From elsewhere",
                                                                      verseReferences: [six, seven])
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.isLoading }
            try await wait(shown.host) { !draft.isLoading }
            await pages.pageHasAnswered(web)
            #expect(draft.current.content.contains("Body 6") && draft.current.content.contains("---"))
            // Typed in the note from before, it keeps the rest of that one.
            #expect(draft.current.title == "Note 6" && draft.current.verseReferences == [six])
            #expect(draft.changedElsewhere && draft.saved.content == "From elsewhere")
            shown.host.layoutSubtreeIfNeeded()
            let onPage = await pages.evaluate(web, "window.editorAPI.getContent()") as? String
            #expect(onPage == draft.current.content)
            await pages.runHeldTimers(web)
        }
    }

    /// The last button of this name, or the last that comes before some words.
    private func button(_ name: String, before words: String? = nil, in view: NSView) -> NSObject? {
        var all = elements(under: view)
        if let words { all = Array(all.prefix { !text(of: $0).contains(words) }) }
        return all.last { ask($0, "accessibilityRole") as? String == "AXButton" && text(of: $0) == name }
    }

    private func press(_ element: NSObject?) throws {
        _ = try #require(element).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private func isEnabled(_ element: NSObject?) -> Bool {
        element?.value(forKey: "accessibilityEnabled") as? Bool == true
    }

    /// Cards enough below the open one to scroll it well out of sight.
    private func fillChapter(_ shown: Shown) async throws {
        for verse in 62_004_008...62_004_021 {
            try await shown.model.savePersonalNote(
                reference: verse, title: nil, content: String(repeating: "Love is from God. ", count: 20),
                verseReferences: [verse], footnotes: [])
        }
    }

    /// Scrolls the open card out of sight. The page holds the keyboard, whose
    /// pause of the scroll link ends as the row goes. Returns the way back.
    private func scrollAway(_ shown: Shown) async throws -> @MainActor () -> Void {
        try await wait(shown.host) { isEnabled(button("Bold", in: shown.host)) }
        try #require(page(in: shown.host)).onFocusChanged?(true)
        try await wait(shown.host) { shown.link.isSuspended }
        let scroll = try #require(views(in: shown.host).lazy.compactMap { $0 as? NSScrollView }.first {
            ($0.documentView?.frame.height ?? 0) > 1_500
        })
        let top = scroll.contentView.bounds.origin
        @MainActor func scrollTo(_ point: NSPoint) {
            scroll.contentView.scroll(to: point)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        // The stack grows as its cards are drawn, so its end is looked for
        // again each time. A scroll to where it already is tells SwiftUI nothing.
        var nudge: CGFloat = 0
        try await wait(shown.host) {
            guard shown.link.isSuspended else { return true }
            nudge = 1 - nudge
            scrollTo(NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height - nudge))
            return false
        }
        try #require(titles(in: shown.host).isEmpty)
        return { scrollTo(top) }
    }

    /// The card's page stays up while the lazy stack hides its row, so everything that works on the page must too.
    @Test(arguments: ["Save", "a reload"])
    func anEditorScrolledAwayAndBackKeepsItsPage(then: String) async throws {
        try await withAssistiveReading { try await withPane { shown in
            try await fillChapter(shown)
            let (draft, web, typed) = try await typeUnreported(on: six, shown)
            let editor = try #require(page(in: shown.host))
            let scrollBack = try await scrollAway(shown)
            try #require(editor.page != nil)
            if then == "a reload" {
                try await shown.model.library.setPersonalVerseNote(
                    reference: six, title: "Note 6", content: "From elsewhere")
            } else {
                draft.current.title = "Note 6, again"
            }
            scrollBack()
            try await wait(shown.host) { !titles(in: shown.host).isEmpty && !draft.isLoading }
            #expect(page(in: shown.host) === editor)
            #expect(isEnabled(button("Bold", in: shown.host)))
            #expect(shown.link.isSuspended)
            if then == "a reload" {
                // The row's return reads the note again.
                try await wait(shown.host) { draft.saved.content == "From elsewhere" }
                #expect(draft.current.content == typed && draft.changedElsewhere)
            } else {
                try press(button("Save", in: shown.host))
                try await wait(shown.host) { !draft.isSaving && draft.saved.title == "Note 6, again" }
                #expect(try await shown.model.personalNote(for: six)?.content == typed)
            }
            await pages.runHeldTimers(web)
        } }
    }

    /// Fails out of sight, then has the stored note change, so the reload that follows is known to have ended.
    private func failOutOfSight(_ draft: PersonalNoteDraft, _ shown: Shown) async throws -> String {
        let library = shown.model.library
        await draft.attachPicture(library.rootURL.appendingPathComponent("gone.png"), in: library).value
        try await library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
        return try #require(draft.errorMessage)
    }

    @Test func aFailureWhileScrolledAwayIsThereOnReturn() async throws {
        try await withAssistiveReading { try await withPane { shown in
            try await fillChapter(shown)
            let draft = try await open(six, shown)
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            let scrollBack = try await scrollAway(shown)
            let message = try await failOutOfSight(draft, shown)
            try #require(shown.pane.holdsUnsavedNotes && !draft.hasUnsavedEdits)
            scrollBack()
            try await wait(shown.host) { draft.saved.content == "From elsewhere" && !draft.isLoading }
            #expect(draft.errorMessage == message)
            #expect(words(in: shown.host).contains(message))
            // Seen now, it goes once the card is out of sight again.
            _ = try await scrollAway(shown)
            #expect(!shown.pane.holdsUnsavedNotes && !draft.hasUnseenError)
        } }
    }

    @Test(arguments: ["another tab", "the chat"])
    func aFailureBehindAnotherTabOrTheChatIsThereOnReturn(behind: String) async throws {
        try await withPane(editorOnly: true) { shown in
            @MainActor func setCovered(_ isCovered: Bool) {
                if behind == "the chat" { shown.pane.column = isCovered ? .chat : .study }
                else { shown.pane.isOnScreen = !isCovered }
            }
            let draft = try #require(shown.pane.noteDraft(on: six, in: mine))
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            setCovered(true)
            let message = try await failOutOfSight(draft, shown)
            try #require(shown.pane.holdsUnsavedNotes && !draft.hasUnsavedEdits)
            shown.reloads.token = UUID()
            try await wait(shown.host) { draft.saved.content == "From elsewhere" && !draft.isLoading }
            #expect(draft.errorMessage == message && shown.pane.holdsUnsavedNotes)
            setCovered(false)
            #expect(draft.errorMessage == message)
            setCovered(true)
            #expect(!shown.pane.holdsUnsavedNotes && !draft.hasUnseenError)
        }
    }

    @Test func editInReadOpensThatModulesNoteWhileAnotherIsUnsaved() async throws {
        try await withAssistiveReading { try await withPane { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            try await shown.model.savePersonalNote(reference: seven, moduleID: study.id, title: "Note 7 in Study",
                                                   content: "For the study", verseReferences: [seven], footnotes: [])
            let unsaved = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            shown.pane.closeNoteDraft(unsaved)
            shown.defaults.set(true, forKey: "notes.readingMode")
            try await wait(shown.host) { words(in: shown.host).contains("Note 7 in Study") }
            // A module being deleted can't be written in: Read stays, and says why.
            shown.model.editors(in: study.id).closedHere = true
            try press(button("Edit", before: "Note 7 in Study", in: shown.host))
            #expect(shown.reader.selectedVerseReference == nil && shown.defaults.bool(forKey: "notes.readingMode"))
            try await wait(shown.host) { words(in: shown.host).contains("“Study” is being deleted.") }
            shown.model.editors(in: study.id).closedHere = false
            try press(button("Edit", before: "Note 7 in Study", in: shown.host))
            #expect(shown.pane.target(in: shown.model).id == study.id)
            #expect(shown.reader.selectedVerseReference == seven)
            #expect(!shown.defaults.bool(forKey: "notes.readingMode"))
            try #require(shown.pane.target(in: shown.model).id == study.id)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 7 in Study"] }
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(eight, mine)] && unsaved.current.content == "Typed")
            #expect(words(in: shown.host).contains("(My Notes)"))
        } }
    }

    @Test func editOnAnotherModulesNoteKeepsTheWordsJustTyped() async throws {
        try await withAssistiveReading { try await withPane { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            try await shown.model.savePersonalNote(reference: six, moduleID: study.id, title: "Note 6 in Study",
                                                   content: "For the study", verseReferences: [six], footnotes: [])
            let (draft, web, typed) = try await typeUnreported(on: six, shown)
            draft.current.title = "Note 6, again"
            try await wait(shown.host) { words(in: shown.host).contains("Note 6 in Study") }
            try #require(isEnabled(button("Edit", before: "Note 6 in Study", in: shown.host)))
            try press(button("Edit", before: "Note 6 in Study", in: shown.host))
            // The page is read before the pane turns away from it.
            try await wait(shown.host) { draft.current.content == typed }
            await turn()
            try #require(shown.pane.target(in: shown.model).id == study.id)
            try await wait(shown.host) { titles(in: shown.host) == ["Note 6 in Study"] }
            try await pagesAnswer(shown, [draft])
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)])
            #expect(shown.pane.noteDraft(on: six, in: mine) === draft && draft.current.content == typed)
            await pages.runHeldTimers(web)
        } }
    }

    @Test func clearingANewNoteComeBackToKeepsItsEditor() async throws {
        try await withPane { shown in
            shown.pane.composingReference = eight
            let draft = try await open(eight, shown)
            draft.current.content = "Typed"
            shown.reader.focusVerse(six)
            shown.pane.composingReference = six
            try await wait(shown.host) { titles(in: shown.host) == ["Note 6"] }
            try await pagesAnswer(shown, [draft])
            shown.reader.focusVerse(eight)
            try await wait(shown.host) { titles(in: shown.host).isEmpty && draft.isOnAPage }
            draft.current.content = ""
            try await wait(shown.host) { shown.pane.unsavedNotes.isEmpty }
            for _ in 0..<3 {
                await turn()
                shown.host.layoutSubtreeIfNeeded()
            }
            #expect(titleField(in: shown.host) != nil && draft.isOnAPage)
            #expect(shown.pane.noteDraft(on: eight, in: mine) === draft)
        }
    }

    @Test func aPictureCopiedAfterItsVerseWasLeftGoesInItsNote() async throws {
        try await withPane { shown in
            let picture = shown.model.library.rootURL.appendingPathComponent("Dawn [1].png")
            try Data([1, 2, 3]).write(to: picture)
            let draft = try await open(six, shown), library = shown.model.library
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            let copying = DispatchSemaphore(value: 0)
            defer { copying.signal() }
            holdNow(library, until: copying)
            let attached = draft.attachPicture(picture, in: library)
            shown.reader.focusVerse(seven)
            try await pagesAnswer(shown, [draft])
            #expect(draft.isAttaching && !draft.hasUnsavedEdits)
            try #require(shown.pane.noteDraft(on: six, in: mine) === draft && held().contains(six))
            copying.signal()
            await attached.value
            let media = try #require(draft.mediaReferences.first)
            #expect(draft.current.content == "Body 6\n\n![Dawn 1](media/\(media.id))")
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)] && held().contains(six))
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await shown.model.personalNote(for: six)?.content.contains(media.id) == true)
            #expect(shown.pane.noteDraft(on: six, in: mine) == nil)
        }
    }

    @Test func aPictureThatFailsAfterItsVerseWasLeftSaysSoThere() async throws {
        try await withAssistiveReading { try await withPane { shown in
            shown.pane.composingReference = eight
            let draft = try await open(eight, shown), library = shown.model.library
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            let copying = DispatchSemaphore(value: 0)
            defer { copying.signal() }
            holdNow(library, until: copying)
            let attached = draft.attachPicture(library.rootURL.appendingPathComponent("gone.png"), in: library)
            shown.reader.focusVerse(six)
            shown.pane.composingReference = nil
            try await pagesAnswer(shown, [draft])
            copying.signal()
            await attached.value
            let message = try #require(draft.errorMessage)
            #expect(!draft.hasUnsavedEdits && held().contains(eight) && shown.pane.holdsUnsavedNotes)
            try #require(shown.pane.noteDraft(on: eight, in: mine) === draft)
            // Nothing is unsaved, so the line at the top says only what is true.
            try await wait(shown.host) { titles(in: shown.host) == ["Note 6"] }
            #expect(shown.pane.unsavedNotes.isEmpty && !words(in: shown.host).contains("Unsaved:"))
            try #require(words(in: shown.host).contains("Couldn’t finish:"))
            try press(button("1 John 4:8", in: shown.host))
            #expect(shown.reader.selectedVerseReference == eight)
            try await wait(shown.host) { draft.isOnAPage || words(in: shown.host).contains("Add a Note") }
            // Coming back reads the note again, which clears an older message.
            _ = try await shown.model.personalNote(for: eight)
            try await wait(shown.host) { !draft.isLoading }
            #expect(draft.errorMessage == message)
            #expect(words(in: shown.host).contains(message))
            #expect(!words(in: shown.host).contains("Couldn’t finish:"))
            // Shown now, it goes with the editor.
            shown.reader.focusVerse(six)
            try await pagesAnswer(shown, [draft])
            try await wait(shown.host) { titles(in: shown.host) == ["Note 6"] }
            #expect(shown.pane.noteDraft(on: eight, in: mine) == nil && !held().contains(eight))
            #expect(shown.pane.failedNotes.isEmpty)
        } }
    }

    @Test(arguments: ["typed", "nothing typed", "never answers", "never answers, having had the caret"])
    func aTabLeftIsKeptWhileItsPageIsRead(page answer: String) async throws {
        try await withPane { shown in
            let pool = tabPool(), tab = pool.currentID, web = SlowPage()
            let draft = pool.currentStudyPane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
            draft.load(LampVerseNote(reference: eight, content: "As loaded"))
            let page = TipTapEditorCoordinator(mediaScopeID: "note")
            page.reads = reads
            let text = draft.editorContent(for: draft.editorID)
            page.webView = web
            page.currentText = { text.wrappedValue }
            page.onContentChanged = { text.wrappedValue = $0 }
            page.setContent("As loaded")
            page.becomeReady()
            draft.pageOpened(page)
            try #require(page.hasLoadedContent && !draft.hasUnsavedEdits)
            if answer.hasSuffix("caret") {
                page.userContentController(WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": true]))
            }
            // On screen for days, so it is past the limit as soon as it is left.
            let later = Date() + 3 * ReaderTabPool.unseenLimit
            let giveUps = pages.holdingGiveUps { _ = pool.show(UUID(), now: later) }
            try #require(pool.keptIDs.contains(tab))
            pool.releaseHidden()
            try #require(pool.keptIDs.contains(tab))
            if answer.hasPrefix("never answers") {
                for giveUp in giveUps { giveUp() }
            } else {
                for reply in web.answers { reply(answer == "typed" ? "Typed to the end" : "As loaded") }
            }
            pool.releaseHidden()
            #expect(pool.keptIDs.contains(tab) == (answer == "typed" || answer.hasSuffix("caret")))
            #expect(draft.current.content == (answer == "typed" ? "Typed to the end" : "As loaded"))
            web.answers = []
        }
    }

    /// File's Save is the note's while it has words to save or the caret, and
    /// Format's rows are its page's while that has the caret.
    @Test func savingAndFormattingFromTheMenusReachTheNoteOnScreen() async throws {
        let tabs = Tabs(self), caret = EditorWithCaret()
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let (draft, web) = try await openPage(on: six, shown)
            let page = try #require(page(in: shown.host)), window = try #require(shown.host.window)
            page.caret = caret
            let registry = CommandPaletteWindows.Registry(
                keyWindow: { shown.host.window }, windows: { [shown.host.window].compactMap { $0 } }, beep: {}, caret: caret
            )
            registry.register(tabs.host, in: window)
            #expect(!tabs.host.canSave && registry.formatTarget == .none)
            registry.step(.save)
            #expect(!draft.isSaving)

            @MainActor func say(focused: Bool) {
                page.userContentController(WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": focused]))
            }
            say(focused: true)
            try await wait(shown.host) { tabs.host.canSave && !web.isHidden }
            // One revealed with the caret in it says so then.
            try await wait(shown.host) { registry.formatTarget == .visual }
            // Nothing typed: nothing is written, whatever date it would give the note.
            let before = try await shown.model.library.verseNotes(reference: six).map(\.lastModified)
            let ended = draft.finishedWrites
            registry.step(.save)
            #expect(!draft.isSaving)
            // The page answers in order.
            await pages.pageHasAnswered(web)
            #expect(!draft.isSaving && draft.finishedWrites == ended)
            #expect(try await shown.model.library.verseNotes(reference: six).map(\.lastModified) == before)

            // Bold from the menu, on the page's words, and off again.
            _ = await pages.evaluate(web, """
                (() => {
                    const root = document.querySelector('.ProseMirror');
                    root.focus();
                    document.getSelection().selectAllChildren(root.querySelector('p'));
                    return true;
                })()
                """)
            await turn()
            registry.format("format.bold")
            #expect(await pages.evaluate(web, "window.editorAPI.getContent()") as? String == "**Body 6**")

            // Covered, only read, or out of sight, before anything has said so.
            for (change, back) in [
                ({ page.isInUse = false }, { page.isInUse = true }), ({ page.setViewMode(.read) }, { page.setViewMode(.edit) }),
                ({ web.isHidden = true }, { web.isHidden = false }),
            ] as [(() -> Void, () -> Void)] {
                change()
                registry.format("format.italic")
                back()
            }
            await turn()
            #expect(await pages.evaluate(web, "window.editorAPI.getContent()") as? String == "**Body 6**")
            #expect(registry.formatTarget == .visual)

            // Typed and not yet told of, it is saved whole.
            registry.step(.save)
            try await wait(shown.host) { draft.finishedWrites == ended + 1 }
            #expect(draft.saved.content == "**Body 6**")
            #expect(try await shown.model.library.verseNotes(reference: six).map(\.content) == ["**Body 6**"])

            say(focused: false)
            try await wait(shown.host) { !tabs.host.canSave }
            #expect(registry.formatTarget == .none)
            // Words to save, with the caret elsewhere, as its button had it.
            draft.current.content = "Typed"
            try await wait(shown.host) { tabs.host.canSave }
            // Behind the chat it isn't on screen.
            shown.pane.column = .chat
            try await wait(shown.host) { !tabs.host.canSave }
            await pages.runHeldTimers(web)
        }
    }

    private func registry(of tabs: Tabs, _ shown: Shown) throws -> CommandPaletteWindows.Registry {
        let window = try #require(shown.host.window)
        let registry = CommandPaletteWindows.Registry(
            keyWindow: { [weak window] in window }, windows: { [weak window] in [window].compactMap { $0 } }, beep: {}, caret: EditorWithCaret()
        )
        registry.register(tabs.host, in: window)
        return registry
    }

    private func say(focused: Bool, _ page: TipTapEditorCoordinator) {
        page.userContentController(WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": focused]))
    }

    /// The page says that the caret has gone before it says what was typed.
    /// It is asked, and if it doesn't answer, it is asked again by ⌘S.
    @Test(arguments: [true, false])
    func whatWasTypedJustBeforeTheCaretWentIsSaved(answers: Bool) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let registry = try registry(of: tabs, shown)
            let (draft, web, text) = try await typeUnreported(on: six, shown)
            let page = try #require(page(in: shown.host))
            page.caret = EditorWithCaret()
            say(focused: true, page)
            try await wait(shown.host) { tabs.host.canSave }
            let giveUps = pages.holdingGiveUps { say(focused: false, page) }
            if !answers { giveUps.forEach { $0() } }
            var turns = 0, isOffered = true
            try await wait(shown.host) {
                turns += 1
                isOffered = isOffered && tabs.host.canSave
                return !isOffered || (answers ? draft.hasUnsavedEdits : turns > 200)
            }
            try #require(isOffered)
            #expect(draft.hasUnsavedEdits == answers)
            let ended = draft.finishedWrites
            registry.step(.save)
            // Only words it has are being saved before the page answers.
            #expect(draft.isSaving == answers)
            try await wait(shown.host) { draft.finishedWrites == ended + 1 }
            #expect(draft.saved.content == text)
            #expect(try await shown.model.personalNote(for: six)?.content == text)
            // It has told all it had.
            try await wait(shown.host) { !tabs.host.canSave }
            await pages.runHeldTimers(web)
        }
    }

    /// Save as chosen in the notes of this pane, for the note of its verse.
    func press(_ draft: PersonalNoteDraft, _ shown: Shown) -> NoteSavePress {
        NoteSavePress(draft: draft, pane: shown.pane, reader: shown.reader, model: shown.model)
    }

    /// With a page or without one, as before it is ready.
    @Test func aSaveWithNothingToSaveWritesNothing() async throws {
        try await withPane { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown), ended = draft.finishedWrites, press = press(draft, shown)
            try await wait(shown.host) { press.isOnScreen }
            // One whose note couldn't be read is not offered.
            let unread = PersonalNoteDraft(reference: six, target: draft.target)
            unread.isLoading = false
            #expect(!self.press(unread, shown).isOnScreen)
            press(reading: nil)
            #expect(!draft.isSaving)
            var wasSaving: Bool?
            press { then in
                wasSaving = draft.isSaving
                then()
            }
            #expect(wasSaving == false)
            #expect(draft.finishedWrites == ended && !draft.isSaving)
            // Nor while the note is being deleted, which would bring it back.
            draft.current.content = "Typed"
            draft.isSaving = true
            press(reading: nil)
            press { $0() }
            draft.isSaving = false
            for _ in 0..<20 { await turn() }
            #expect(draft.finishedWrites == ended + 1)
            #expect(try await shown.model.personalNote(for: six)?.content == "Body 6")
        }
    }

    enum NewsLands: CaseIterable {
        case afterTheSave, asThePageIsRead
        /// Saved by another draft: as the page is read, and just before it answers.
        case fromAnotherDraft, atOnce
    }

    /// A save that finds nothing typed is no write, so a note stored before
    /// it, or as it reads the page, is still taken.
    @Test(arguments: NewsLands.allCases)
    func aSaveWithNothingToSaveTurnsNoNewsAway(_ lands: NewsLands) async throws {
        try await withPane(editorOnly: true) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let (draft, web) = try await openPage(on: six, shown), library = shown.model.library
            let press = press(draft, shown)
            try await wait(shown.host) { press.isOnScreen }
            try await library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            var answer: (() -> Void)?
            press { answer = $0 }
            let answers = try #require(answer), release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            @MainActor func isTaken() -> Bool { !draft.isLoading && draft.current.content == "From elsewhere" }
            switch lands {
            case .fromAnotherDraft, .atOnce:
                draft.hear(of: try await shown.model.personalNote(for: six), holdsRecovery: false)
                if lands == .fromAnotherDraft { try await wait(shown.host, until: isTaken) }
            case .afterTheSave, .asThePageIsRead:
                holdNow(library, until: release)
                shown.reloads.token = UUID()
                try await wait(shown.host) { draft.isLoading }
                if lands == .asThePageIsRead {
                    release.signal()
                    try await wait(shown.host, until: isTaken)
                }
            }
            answers()
            release.signal()
            try await wait(shown.host, until: isTaken)
            #expect(!draft.isSaving && !draft.hasUnsavedEdits && !draft.changedElsewhere)
            await pages.runHeldTimers(web)
        }
    }

    /// With words to save, it is saving from the press, and a note being
    /// saved isn't deleted.
    @Test func aNoteIsNotDeletedWhileItsPageIsReadForASave() async throws {
        try await withPane { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown), press = press(draft, shown), ended = draft.finishedWrites
            draft.current.content = "Typed"
            var answer: (() -> Void)?
            press { answer = $0 }
            try await wait(shown.host) { answer != nil }
            let deletion = NoteDeletion(reference: six, target: draft.target, draft: draft)
            #expect(deletion.confirm(in: shown.model) == nil)
            answer?()
            try await wait(shown.host) { draft.finishedWrites > ended }
            #expect(draft.finishedWrites == ended + 1)
            #expect(try await shown.model.personalNote(for: six)?.content == "Typed")
            await deletion.confirm(in: shown.model)?.value
            #expect(try await shown.model.personalNote(for: six) == nil)
        }
    }

    /// The page can answer while the note is still being deleted. A save then
    /// would follow the deletion, and bring the note back.
    @Test func aPageThatAnswersDuringADeletionSavesNothing() async throws {
        try await withPane { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown), press = press(draft, shown), ended = draft.finishedWrites
            try await wait(shown.host) { press.isOnScreen }
            var answer: (() -> Void)?
            press { answer = $0 }
            let answers = try #require(answer), release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            holdNow(shown.model.library, until: release)
            let deleting = try #require(NoteDeletion(reference: six, target: draft.target, draft: draft).confirm(in: shown.model))
            draft.current.content = "Typed"
            try #require(draft.isSaving && press.isOnScreen && !draft.owesWords)
            answers()
            for _ in 0..<20 { await turn() }
            #expect(draft.isSaving && draft.finishedWrites == ended)
            release.signal()
            await deleting.value
            for _ in 0..<20 { await turn() }
            try await wait(shown.host) { !draft.isSaving }
            #expect(draft.finishedWrites == ended + 1)
            #expect(try await shown.model.personalNote(for: six) == nil)
            #expect(draft.current.content.isEmpty && !draft.hasUnsavedEdits)
        }
    }

    enum NoteLeft: CaseIterable { case tab, pane, tool, verse, module, chat }

    /// `module` is another that notes can be written in.
    private func goAway(_ left: NoteLeft, _ shown: Shown, module: String, tab: () -> Void) {
        switch left {
        case .tab: tab()
        case .pane: shown.pane.column = nil
        case .tool: shown.pane.apply(.showTool(.commentary))
        case .verse: shown.reader.focusVerse(seven)
        case .module: #expect(shown.pane.chooseNoteModule(module, in: shown.model))
        case .chat: shown.pane.column = .chat
        }
    }

    enum Meanwhile: Equatable {
        case heardOfAnotherNote, readAnotherNote, isReadAgain, askedByAClosing, left(NoteLeft)
        static let all = [heardOfAnotherNote, readAnotherNote, isReadAgain, askedByAClosing] + NoteLeft.allCases.map(left)
    }

    /// What the page brings is saved only in the note as it was when Save was
    /// chosen. Otherwise it stays in the draft, unsaved.
    @Test(arguments: Meanwhile.all)
    func aNoteThatHasMovedOnIsNotSavedAsItsPageAnswers(_ meanwhile: Meanwhile) async throws {
        try await withPane { shown in
            let other = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            shown.pane.showVerseNotes(in: shown.model)
            let (draft, web) = try await openPage(on: six, shown), press = press(draft, shown)
            try await wait(shown.host) { press.isOnScreen }
            var answer: (() -> Void)?
            press { answer = $0 }
            let answers = try #require(answer)
            if [.heardOfAnotherNote, .readAnotherNote].contains(meanwhile) {
                try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            }
            let news = try await shown.model.personalNote(for: six), stored = news?.content
            draft.current.content = "Typed"
            switch meanwhile {
            case .heardOfAnotherNote: draft.hear(of: news, holdsRecovery: false)
            case .readAnotherNote: draft.take(news, readAfter: draft.finishedWrites)
            case .isReadAgain: draft.isLoading = true
            case .askedByAClosing: draft.readPage()
            case .left(let left):
                // Only this tab's pane: showing another tab reads the page too.
                goAway(left, shown, module: other.id) { shown.pane.isOnScreen = false }
                try #require(!draft.owesWords)
            }
            answers()
            draft.isLoading = false
            #expect(!draft.isSaving)
            #expect(draft.current.content == "Typed" && draft.hasUnsavedEdits)
            #expect(draft.changedElsewhere == (stored == "From elsewhere"))
            for _ in 0..<20 { await turn() }
            #expect(try await shown.model.personalNote(for: six)?.content == stored)
            await pages.runHeldTimers(web)
        }
    }

    /// A tab closed just after ⌘S leaves the save to it, which may replace a
    /// change the reader was told of. One nobody asked for may not.
    @Test func aTabClosedAsItsNoteIsSavedWaitsForThatSave() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let registry = try registry(of: tabs, shown)
            let (draft, web, text) = try await typeUnreported(on: six, shown)
            draft.current.title = "Mine"
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            draft.take(try await shown.model.personalNote(for: six), readAfter: draft.finishedWrites)
            try #require(draft.changedElsewhere)
            try await wait(shown.host) { tabs.host.canSave }
            registry.step(.save)
            tabs.pressCommandW()
            try await wait(shown.host) { tabs.closed.count == 1 || !tabs.kept.isEmpty }
            #expect(tabs.kept.isEmpty)
            #expect(try await shown.model.personalNote(for: six)?.content == text)
            await pages.runHeldTimers(web)
        }
    }

    /// One save at a time. Save is refused meanwhile, and what is typed then
    /// is offered again after, or saved as the tab closes.
    @Test func whatIsTypedDuringASaveIsLeftForTheNext() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let registry = try registry(of: tabs, shown)
            let (draft, web, first) = try await typeUnreported(on: six, shown)
            let page = try #require(page(in: shown.host))
            page.caret = EditorWithCaret()
            say(focused: true, page)
            try await wait(shown.host) { tabs.host.canSave }
            let ended = draft.finishedWrites, release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            holdNow(shown.model.library, until: release)
            registry.step(.save)
            try await wait(shown.host) { draft.isSaving }
            let second = await pages.evaluate(
                web, "window.editorAPI.insertHorizontalRule(); window.editorAPI.getContent()") as? String
            try #require(second != first && draft.current.content == first)
            try await wait(shown.host) { !tabs.host.canSave }
            for _ in 0..<3 { registry.step(.save) }
            #expect(draft.finishedWrites == ended && draft.isSaving)
            release.signal()
            try await wait(shown.host) { !draft.isSaving && tabs.host.canSave }
            #expect(draft.finishedWrites == ended + 1)
            #expect(try await shown.model.personalNote(for: six)?.content == first)
            tabs.pressCommandW()
            try await wait(shown.host) { tabs.closed.count == 1 }
            #expect(try await shown.model.personalNote(for: six)?.content == second)
            #expect(tabs.kept == [])
            await pages.runHeldTimers(web)
        }
    }

    /// Hidden with its pane or its tab, behind the chat, or left for another
    /// tool, verse or module, a note isn't ⌘S's from that moment, drawn or not,
    /// and its words are saved as its window closes. With some of them told
    /// of, a save that got through would begin at once.
    @Test(arguments: NoteLeft.allCases, [true, false])
    func aNoteOutOfSightIsLeftForItsWindowToSave(_ left: NoteLeft, hasToldOfSome: Bool) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let other = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            shown.pane.showVerseNotes(in: shown.model)
            let registry = try registry(of: tabs, shown)
            let (draft, web, text) = try await typeUnreported(on: six, shown)
            let page = try #require(page(in: shown.host))
            page.caret = EditorWithCaret()
            say(focused: true, page)
            try await wait(shown.host) { tabs.host.canSave }
            let ended = draft.finishedWrites
            if hasToldOfSome { draft.current.title = "Mine" }
            goAway(left, shown, module: other.id) { tabs.pool.show(tabs.ids[1]) }
            registry.step(.save)
            #expect(!draft.isSaving)
            // The chat covers the page, which stays, and takes its caret.
            if left == .chat { say(focused: false, page) }
            try await wait(shown.host) { !tabs.host.canSave && draft.current.content == text }
            registry.step(.save)
            #expect(draft.finishedWrites == ended && !draft.isSaving)
            tabs.closeWindow()
            try await wait(shown.host) { tabs.windowsClosed == 1 }
            #expect(try await shown.model.personalNote(for: six)?.content == text)
            await pages.runHeldTimers(web)
        }
    }

    /// The page takes ⌘B before the menus are asked, so Bold is done once.
    @Test func boldsKeyInAFocusedNoteTogglesOnce() async throws {
        let tabs = Tabs(self), caret = EditorWithCaret()
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let (_, web) = try await openPage(on: six, shown)
            let page = try #require(page(in: shown.host)), window = try #require(shown.host.window)
            page.caret = caret
            page.userContentController(WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": true]))
            try #require(window.makeFirstResponder(web))
            _ = await pages.evaluate(web, """
                (() => {
                    const root = document.querySelector('.ProseMirror');
                    root.focus();
                    document.getSelection().selectAllChildren(root.querySelector('p'));
                    window.boldKeys = 0;
                    window.addEventListener('keydown', e => { if (e.key === 'b' && e.metaKey) window.boldKeys += 1; }, true);
                    return true;
                })()
                """)
            var chosen = 0
            for (presses, text) in [(1, "**Body 6**"), (2, "Body 6")] {
                let press = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
                // The page is asked, and then the main menu. Asked of itself:
                // SwiftUI passes no key on in a window that hasn't the keys.
                try #require(window.firstResponder === web)
                if !web.performKeyEquivalent(with: press) {
                    chosen += 1
                    caret.editor?.format("format.bold")
                }
                var pressed: Int?
                for _ in 0..<2_000 where pressed != presses {
                    pressed = await pages.evaluate(web, "window.boldKeys") as? Int
                }
                #expect(pressed == presses)
                #expect(chosen == 0)
                #expect(await pages.evaluate(web, "window.editorAPI.getContent()") as? String == text)
            }
            await pages.runHeldTimers(web)
        }
    }

    /// ⌘W in a note whose page has yet to report what was typed, or has nothing to report. What it had is saved.
    @Test(arguments: [true, false])
    func closingByKeysReadsThePageFirst(isTyped: Bool) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft: PersonalNoteDraft, web: WKWebView, words: String
            if isTyped {
                (draft, web, words) = try await typeUnreported(on: six, shown)
            } else {
                (draft, web) = try await openPage(on: six, shown)
                words = draft.current.content
            }
            shown.host.window?.makeFirstResponder(web)
            // Twice, as a key held a moment too long: one answer.
            tabs.pressCommandW()
            tabs.pressCommandW()
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            await turn()
            #expect(tabs.closed == [tabs.ids[0]] && tabs.kept.isEmpty && tabs.windowsClosed == 0)
            #expect(draft.current.content == words && !draft.hasUnsavedEdits)
            #expect(try await shown.model.personalNote(for: six)?.content == words)
            await pages.runHeldTimers(web)
        }
    }

    @Test func closingByKeysClosesATabWithNoNoteOpenAtOnce() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { _ in
            tabs.pressCommandW()
            #expect(tabs.closed == [tabs.ids[0]] && tabs.windowsClosed == 0)
        }
    }

    /// ⌘S and then ⌘W: the tab closes once the note is saved.
    @Test func closingByKeysWaitsForASave() async throws {
        let tabs = Tabs(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await withPane(tabs: tabs) { shown in
            let draft = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            holdNow(shown.model.library, until: saving)
            draft.submit(studyPane: shown.pane, model: shown.model)
            let giveUps = tabs.pressCommandW()
            await turn()
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            saving.signal()
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed == [tabs.ids[0]] && tabs.kept.isEmpty)
            for giveUp in giveUps { giveUp() }
            #expect(tabs.kept.isEmpty)
        }
    }

    /// What it holds isn't known, so the tab stays, and can be asked to close again.
    @Test func closingByKeysKeepsATabWhosePageNeverAnswers() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            // Pressed again while the first waits, it asks nothing more.
            let giveUps = tabs.pressCommandW() + tabs.pressCommandW()
            #expect(web.answers.count == 1)
            for giveUp in giveUps { giveUp() }
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.isEmpty && tabs.kept == [NoteDraftKey(eight, mine)])
            web.answers = []
            tabs.pressCommandW()
            for reply in web.answers { reply("As loaded") }
            try await wait(shown.host) { !tabs.closed.isEmpty || tabs.kept.count > 1 }
            #expect(tabs.closed == [tabs.ids[0]])
            web.answers = []
        }
    }

    /// A page that answers without its words may hold some: the tab stays.
    @Test func closingByKeysKeepsATabWhosePageCantSayWhatItHolds() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            tabs.pressCommandW()
            for reply in web.answers { reply(nil) }
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.isEmpty && tabs.kept == [NoteDraftKey(eight, mine)])
            web.answers = []
            tabs.pressCommandW()
            for reply in web.answers { reply("As loaded") }
            try await wait(shown.host) { !tabs.closed.isEmpty || tabs.kept.count > 1 }
            #expect(tabs.closed == [tabs.ids[0]])
            web.answers = []
        }
    }

    /// The page takes typing while ⌘W waits for the note's save.
    @Test(arguments: [true, false])
    func closingByKeysReadsThePageAgainAfterASave(typesOn: Bool) async throws {
        let tabs = Tabs(self), saving = DispatchSemaphore(value: 0)
        // The second read begins when it will, so its wait can't be held.
        reads.patience = 600
        defer { saving.signal() }
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            draft.current.title = "Typed"
            holdNow(shown.model.library, until: saving)
            draft.submit(studyPane: shown.pane, model: shown.model)
            tabs.pressCommandW()
            for reply in web.answers { reply("As loaded") }
            web.answers = []
            saving.signal()
            try await wait(shown.host) { !web.answers.isEmpty || !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            web.holds = typesOn ? "Typed on" : "As loaded"
            for reply in web.answers { reply(web.holds) }
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed == [tabs.ids[0]] && tabs.kept.isEmpty)
            #expect(try await shown.model.personalNote(for: eight)?.content == web.holds)
            web.answers = []
        }
    }

    /// Every tab goes with its window, those out of sight too.
    @Test(arguments: ["no note", "nothing typed", "typed", "changed"], [false, true])
    func closingAWindowByKeysAsksEveryTabsNotes(_ note: String, isHidden: Bool) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            guard note != "no note" else {
                tabs.closeWindow()
                #expect(tabs.windowsClosed == 1 && tabs.kept.isEmpty)
                return
            }
            // Refused where another device has written one meanwhile.
            if note == "changed" { try await shown.model.library.setPersonalVerseNote(reference: eight, content: "Elsewhere") }
            let (_, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            if isHidden {
                // Left with its page read, and not evicted for it.
                _ = pages.holdingGiveUps { _ = tabs.pool.show(tabs.ids[1]) }
                for reply in web.answers { reply("") }
                web.answers = []
                try #require(tabs.pool.studyPane(for: tabs.ids[0]) === shown.pane && tabs.pool.currentID == tabs.ids[1])
            }
            tabs.closeWindow()
            #expect(tabs.windowsClosed == 0 && tabs.kept.isEmpty)
            web.holds = note == "nothing typed" ? "" : "Typed on"
            for reply in web.answers { reply(web.holds) }
            try await wait(shown.host) { tabs.windowsClosed > 0 || !tabs.kept.isEmpty }
            #expect(tabs.windowsClosed == (note == "changed" ? 0 : 1))
            #expect(tabs.kept == (note == "changed" ? [NoteDraftKey(eight, mine)] : []))
            #expect(tabs.keptIn == (note == "changed" ? tabs.ids[0] : nil))
            #expect(try await shown.model.personalNote(for: eight)?.content
                == ["typed": "Typed on", "changed": "Elsewhere"][note])
            web.answers = []
        }
    }

    /// A save that takes too long keeps the tab, which can be asked to close again.
    @Test func closingByKeysKeepsATabWhoseSaveTakesTooLong() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            draft.isSaving = true
            let giveUps = tabs.pressCommandW()
            for reply in web.answers { reply("As loaded") }
            web.answers = []
            await turn()
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            web.holds = "As loaded"
            for giveUp in giveUps { giveUp() }
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.isEmpty && tabs.kept == [NoteDraftKey(eight, mine)])
            draft.isSaving = false
            tabs.pressCommandW()
            try await wait(shown.host) { !tabs.closed.isEmpty || tabs.kept.count > 1 }
            #expect(tabs.closed == [tabs.ids[0]])
        }
    }

    /// Another verse's page is still being let go of, and this one is typed in meanwhile.
    @Test(arguments: [true, false])
    func closingByKeysReadsThePageAgainAfterAnothersIsLetGo(typesOn: Bool) async throws {
        let tabs = Tabs(self)
        // The second read begins when it will, so its wait can't be held.
        reads.patience = 600
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown)
            let (other, otherWeb) = openSlowPage(on: six, shown)
            defer { (web.coordinator, otherWeb.coordinator) = (nil, nil) }
            try letGo(otherWeb, of: other, shown)
            tabs.pressCommandW()
            for reply in web.answers { reply("As loaded") }
            web.answers = []
            await turn()
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            answer(otherWeb, "As loaded")
            try await wait(shown.host) { !web.answers.isEmpty || !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            // No such note is stored now, so what is typed on with can't be saved over it.
            web.holds = typesOn ? "Typed on" : "As loaded"
            for reply in web.answers { reply(web.holds) }
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed == (typesOn ? [] : [tabs.ids[0]]))
            #expect(tabs.kept == (typesOn ? [NoteDraftKey(eight, mine)] : []))
            #expect(draft.current.content == web.holds)
            web.answers = []
        }
    }

    /// ⌘T while ⌘W waits: the new tab was never asked, so the window stays.
    @Test func aWindowStaysWhereATabIsOpenedAsItWaits() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            tabs.closeWindow()
            _ = pages.holdingGiveUps { _ = tabs.pool.show(tabs.ids[1]) }
            for reply in web.answers { reply("As loaded") }
            web.answers = []
            await turn()
            await turn()
            #expect(!shown.pane.isClosing && tabs.windowsClosed == 0 && tabs.kept.isEmpty)
            tabs.closeWindow()
            for reply in web.answers { reply("As loaded") }
            try await wait(shown.host) { tabs.windowsClosed > 0 || !tabs.kept.isEmpty }
            #expect(tabs.windowsClosed == 1)
            web.answers = []
        }
    }

    /// An answer about the text before a reload says nothing of what is there now.
    @Test func aReadOvertakenByAReloadIsNotAnAnswer() async throws {
        try await withPane { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            let page = try #require(web.coordinator)
            var known: [Bool] = []
            _ = pages.holdingGiveUps { page.flush(answered: { known.append($0) }) }
            page.setContent("From elsewhere")
            for reply in web.answers { reply("As loaded") }
            #expect(known == [false])
            web.answers = []
        }
    }

    /// A note open in a page that answers when the test has it: one read
    /// from the library, though nothing is stored, or a new one.
    func openSlowPage(on verse: Int, _ shown: Shown, isNew: Bool = false) -> (draft: PersonalNoteDraft, page: SlowPage) {
        let draft = shown.pane.openNoteDraft(on: verse, in: NoteTarget(mine, in: shown.model)), web = SlowPage()
        draft.load(isNew ? nil : LampVerseNote(reference: verse, content: "As loaded"))
        web.loaded = draft.current.content
        let page = TipTapEditorCoordinator(mediaScopeID: "note")
        page.reads = reads
        let text = draft.editorContent(for: draft.editorID)
        page.webView = web
        page.currentText = { text.wrappedValue }
        page.onContentChanged = { text.wrappedValue = $0 }
        page.setContent(web.loaded)
        page.becomeReady()
        draft.pageOpened(page)
        web.coordinator = page
        return (draft, web)
    }

    /// Closing would lose the word of a failure only until it has been in sight.
    @Test func closingByKeysShowsAFailureOnce() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown)
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            shown.pane.column = .chat
            _ = try await failOutOfSight(draft, shown)
            try #require(!draft.hasUnsavedEdits && draft.hasUnseenError)
            tabs.pressCommandW()
            try await wait(shown.host) { !tabs.kept.isEmpty && shown.pane.noteToBringIntoView == nil }
            #expect(tabs.closed.isEmpty)
            tabs.pressCommandW()
            try await wait(shown.host) { !tabs.closed.isEmpty || tabs.kept.count > 1 }
            #expect(tabs.closed == [tabs.ids[0]])
        }
    }

    @Test(arguments: ["another tool", "a pin", "the chat", "a shut column", "Read", "another verse", "scrolled away"])
    func theNoteThatKeepsATabIsBroughtIntoView(from place: String) async throws {
        let tabs = Tabs(self)
        try await withAssistiveReading { try await withPane(tabs: tabs) { shown in
            try await fillChapter(shown)
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown)
            tabs.pool.current.focusVerse(six)
            draft.current.title = "Note typed"
            try await wait(shown.host) { titles(in: shown.host) == ["Note typed"] }
            // Changed meanwhile on another device, so it can't be saved.
            try await shown.model.library.setPersonalVerseNote(reference: six, title: "Note 6", content: "From elsewhere")
            switch place {
            case "another tool": shown.pane.apply(.showTool(.commentary))
            case "a pin": shown.pane.apply(.pin(.writing(moduleID: "module", id: "id", title: "Morning")))
            case "the chat": shown.pane.column = .chat
            case "a shut column": shown.pane.column = nil
            case "Read": shown.defaults.set(true, forKey: "notes.readingMode")
            case "another verse": shown.reader.focusVerse(62_004_020)
            default: _ = try await scrollAway(shown)
            }
            if !["the chat", "scrolled away"].contains(place) {
                try await wait(shown.host) { titles(in: shown.host) != ["Note typed"] }
            }
            // The Reader has been scrolled on, which a tool shown again would follow.
            if place != "scrolled away" { shown.link.readerDidScroll(to: 62_004_018) }
            tabs.pressCommandW()
            try await wait(shown.host) { !tabs.kept.isEmpty && shown.pane.noteToBringIntoView == nil }
            #expect(tabs.kept == [NoteDraftKey(six, mine)] && tabs.closed.isEmpty)
            #expect(shown.pane.column == .study && shown.pane.study.showing == .tool(.notes))
            #expect(shown.reader.selectedVerseReference == six)
            try await wait(shown.host) { titles(in: shown.host) == ["Note typed"] }
            #expect(words(in: shown.host).contains("changed elsewhere"))
            let field = try #require(titleField(in: shown.host)), window = try #require(shown.host.window)
            let top = shown.host.bounds.height - field.convert(field.bounds, to: nil).maxY
            #expect(window.contentView === shown.host && (0..<400).contains(top), "\(top) from the top")
        } }
    }

    /// The verse being read's, though another's comes first in the chapter.
    @Test func ofSeveralNotesTheOneOnTheVerseBeingReadIsShown() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            // Each is new here, and written elsewhere since.
            try await shown.model.library.setPersonalVerseNote(reference: eight, content: "Elsewhere")
            for verse in [six, seven, eight] {
                shown.pane.closeNoteDraft(shown.pane.typeNote("Typed", at: verse, in: shown.model))
            }
            for (count, (verse, note)) in [(seven, seven), (nil, six), (62_004_020, six)].enumerated() {
                tabs.pool.current.focusVerse(verse)
                tabs.pressCommandW()
                try await wait(shown.host) { tabs.kept.count > count || !tabs.closed.isEmpty }
                #expect(tabs.kept.last == NoteDraftKey(note, mine))
            }
            #expect(tabs.kept.count == 3 && tabs.closed.isEmpty)
        }
    }

    @Test func aSaveKeepsThePageUntilItAnswers() async throws {
        try await withPane { shown in
            let draft = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            let web = SlowPage()
            var page: TipTapEditorCoordinator? = TipTapEditorCoordinator(mediaScopeID: "note")
            page?.reads = reads
            weak var kept = page
            let text = draft.editorContent(for: draft.editorID)
            page?.webView = web
            page?.currentText = { text.wrappedValue }
            page?.onContentChanged = { text.wrappedValue = $0 }
            page?.setContent("Typed")
            page?.becomeReady()
            try #require(page?.hasLoadedContent == true)
            var giveUps: [() -> Void] = []
            let save = draft.save(reading: { [weak page] then in
                giveUps = pages.holdingGiveUps { page?.flush(then: then) }
            }, studyPane: shown.pane, model: shown.model)
            try await wait(shown.host) { !web.answers.isEmpty }
            page = nil
            #expect(kept != nil)
            for answer in web.answers { answer("Typed to the end") }
            // Ends the save if the answer reached nobody.
            for giveUp in giveUps { giveUp() }
            await save.value
            #expect(try await shown.model.personalNote(for: eight)?.content == "Typed to the end")
            web.answers = []
            #expect(kept == nil)
        }
    }

    @Test func theSpokenVerseLeavesTheOneBeingWrittenOn() async throws {
        try await withPane { shown in
            _ = try await open(six, shown)
            try await wait(shown.host) { page(in: shown.host)?.onFocusChanged != nil }
            let page = try #require(page(in: shown.host))
            page.onFocusChanged?(true)
            try await wait(shown.host) { shown.link.isSuspended }
            shown.reader.followSpokenVerse(seven, link: shown.link)
            #expect(shown.reader.selectedVerseReference == six)
            page.onFocusChanged?(false)
            try await wait(shown.host) { !shown.link.isSuspended }
            shown.reader.followSpokenVerse(seven, link: shown.link)
            #expect(shown.reader.selectedVerseReference == seven)
            shown.reader.followSpokenVerse(nil, link: shown.link)
            #expect(shown.reader.selectedVerseReference == seven)
        }
    }

    private struct DeletionAsked: View {
        let deletion: NoteDeletion
        let model: LibraryModel
        @State private var isAsked = false
        var body: some View {
            Color.clear.onAppear { isAsked = true }
                .noteDeletionDialog(deletion, isPresented: $isAsked, in: model)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_NOTE_DRAFT_CAPTURES"] != nil))
    func unsavedNotesDrawOffScreen() async throws {
        let out = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LAMP_NOTE_DRAFT_CAPTURES"]))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await withPane(dark: dark) { shown in
                // Only a failure, with nothing unsaved.
                let failed = shown.pane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
                failed.load(nil)
                failed.fail("The picture could not be copied.")
                shown.pane.closeNoteDraft(failed)
                _ = try await open(six, shown)
                try await wait(shown.host) {
                    titles(in: shown.host) == ["Note 6"] && page(in: shown.host)?.webView?.isHidden == false
                }
                try draw(shown.host, to: out, "could-not-finish", dark)
                failed.revert()

                let draft = try await open(seven, shown)
                draft.current.content = "Test the spirits, for love is known by what it confesses about the Son."
                shown.pane.closeNoteDraft(shown.pane.typeNote("Later", at: 62_005_002, in: shown.model))
                _ = try await open(six, shown)
                try await wait(shown.host) {
                    titles(in: shown.host) == ["Note 6"] && page(in: shown.host)?.webView?.isHidden == false
                }
                try draw(shown.host, to: out, "unsaved-notes", dark)
                // The open verse's words, then the same note changed on another device.
                let open = try #require(shown.pane.noteDraft(on: six, in: mine))
                open.current.content = "We are from God. Whoever knows God listens to us."
                open.take(LampVerseNote(reference: six, title: "Note 6", content: "From elsewhere"),
                          readAfter: open.finishedWrites)
                try await wait(shown.host) {
                    page(in: shown.host)?.lastKnownMarkdown == open.current.content
                        && page(in: shown.host)?.awaitingReadBack == false
                }
                await pages.pageHasAnswered(try #require(page(in: shown.host)?.webView))
                try draw(shown.host, to: out, "changed-elsewhere", dark)

                // The verse's note in another module, open beside the unsaved one in My Notes.
                let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
                await shown.model.refreshNow()
                try await shown.model.savePersonalNote(
                    reference: six, moduleID: study.id, title: "Note 6 in Study",
                    content: "What does it mean to listen?", verseReferences: [six], footnotes: [])
                shown.pane.chooseNoteModule(study.id, in: shown.model)
                try await wait(shown.host) {
                    titles(in: shown.host) == ["Note 6 in Study"] && page(in: shown.host)?.webView?.isHidden == false
                        && page(in: shown.host)?.lastKnownMarkdown == "What does it mean to listen?"
                }
                await pages.pageHasAnswered(try #require(page(in: shown.host)?.webView))
                try draw(shown.host, to: out, "another-module", dark)

                // What quitting asks, for a note changed elsewhere, one that couldn't be saved, both, and one that lost its pictures.
                let failure = try #require(shown.pane.noteDraft(on: 62_005_002, in: mine))
                failure.fail("The disk is full.", toSave: true)
                let finished = shown.pane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
                finished.load(nil)
                finished.fail("Study was deleted, so this note was saved in My Notes. Its pictures could not be kept.")
                defer {
                    finished.load(nil)
                    shown.pane.closeNoteDraft(finished)
                }
                let unsaved = [open, failure, finished].map { NotesAtQuit.Unsaved(window: NSWindow(), tab: UUID(), draft: $0) }
                for (name, notes) in [("quit-changed", [unsaved[0]]), ("quit-failed", [unsaved[1]]), ("quit-both", Array(unsaved.prefix(2))),
                                      ("quit-lost-pictures", [unsaved[2]])] {
                    let alert = NotesAtQuit.alert(about: notes)
                    alert.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    alert.layout()
                    try draw(try #require(alert.window.contentView), to: out, name, dark)
                }

                // Those only the reader can settle: the same note in two tabs, a footnote without its ID, a page that
                // didn't answer and a picture still being copied. Then the first two and the page as the note says them.
                @MainActor func ask(_ name: String, _ drafts: [PersonalNoteDraft]) throws {
                    let alert = NotesAtQuit.alert(about: drafts.map { .init(window: NSWindow(), tab: UUID(), draft: $0) })
                    alert.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    alert.layout()
                    try draw(try #require(alert.window.contentView), to: out, name, dark)
                }
                shown.pane.chooseNoteModule(mine, in: shown.model)
                open.keepingTheseWords()()
                open.refuse(.differsInAnotherTab)
                try ask("quit-two-tabs", [open, open])
                failure.refuse(.footnoteWithoutID)
                try ask("quit-footnote", [failure])
                try ask("quit-two-tabs-footnote-pictures", [open, open, failure, finished])
                let copying = PersonalNoteDraft(reference: seven, target: NoteTarget(mine, in: shown.model))
                copying.isAttaching = true
                try ask("quit-copying", [copying])
                let unread = PersonalNoteDraft(reference: eight, target: NoteTarget(mine, in: shown.model))
                unread.failToRead()
                try ask("quit-unread", [unread])
                for name in ["note-two-tabs", "note-footnote", "note-unread"] {
                    open.errorMessage = nil
                    switch name {
                    case "note-two-tabs": open.refuse(.differsInAnotherTab)
                    case "note-footnote": open.refuse(.footnoteWithoutID)
                    default: open.failToRead()
                    }
                    try await wait(shown.host) {
                        titles(in: shown.host) == ["Note 6"] && page(in: shown.host)?.webView?.isHidden == false
                            && page(in: shown.host)?.lastKnownMarkdown == open.current.content
                    }
                    await pages.pageHasAnswered(try #require(page(in: shown.host)?.webView))
                    try draw(shown.host, to: out, name, dark)
                }
                let window = try #require(shown.host.window)
                let other = StudyPaneState(defaults: shown.defaults, scrollDefaults: shown.defaults)
                for name in ["delete-question", "delete-question-pictures"] {
                    if name == "delete-question-pictures" {
                        let draft = other.openNoteDraft(on: six, in: open.target)
                        draft.load(nil)
                        draft.current.mediaJSON = "[]"
                    }
                    let deletion = NoteDeletion(reference: six, target: open.target,
                                                draft: name == "delete-question" ? open : nil, fromReader: true)
                    window.contentView = NSHostingView(rootView: DeletionAsked(deletion: deletion, model: shown.model)
                        .frame(width: 440, height: 760))
                    try await wait(shown.host) {
                        window.contentView?.layoutSubtreeIfNeeded()
                        return window.attachedSheet?.contentView != nil
                    }
                    let sheet = try #require(window.attachedSheet)
                    sheet.appearance = window.appearance
                    sheet.contentView?.layoutSubtreeIfNeeded()
                    try draw(try #require(sheet.contentView), to: out, name, dark)
                    window.endSheet(sheet)
                }
            }
        }
    }

    private func draw(_ view: NSView, to folder: URL, _ name: String, _ dark: Bool) throws {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // A sheet's content draws no ground of its own, and a dark one's white text on none can't be seen.
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            let context = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current = context
            context?.compositingOperation = .destinationOver
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: rep.size).fill(using: .destinationOver)
            NSGraphicsContext.restoreGraphicsState()
        }
        try #require(rep.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
}
