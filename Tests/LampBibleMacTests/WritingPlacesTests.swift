import AppKit
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing
import WebKit
@testable import LampBibleMac

#if DEBUG
/// One library, and windows on Writing that can leave it and come back.
@MainActor
private final class WritingLibrary {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-places-\(UUID().uuidString)", isDirectory: true)
    let temporary = TemporaryDefaults("lamp.places.")
    let model: LibraryModel
    let recording = WritingOpenTally.Recording()
    /// The assistants on screen. None is real: a provider's own view reads
    /// the owner's permissions, wherever the library is.
    private(set) var assistants = 0
    nonisolated static let paragraphs = (1...120).map { "Paragraph \($0) of the writing, long enough to be read." }
    nonisolated static let long = paragraphs.joined(separator: "\n\n")

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        temporary.defaults.set(true, forKey: AIFeatures.key)
        model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        model.writings.summaries.testRecording = recording
        recording.assistantPane = { [weak self] in
            AnyView(Color.clear.onAppear { self?.assistants += 1 }.onDisappear { self?.assistants -= 1 })
        }
    }

    func remove() {
        recording.editorAppeared = nil
        recording.mountCommitted = nil
        recording.assistantPane = nil
        recording.beforeFirstSave = nil
        recording.firstSaved = nil
        recording.beforeBodySearch = nil
        WritingOpenTally.measurement = nil
        temporary.remove()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func add(
        _ title: String, _ content: String = long, id: String = UUID().uuidString,
        module: (id: String, name: String) = ("personal-devotionals", "My Writing"), category: String? = nil, series: String? = nil, media: String? = nil, files: [String] = []
    ) async throws -> String {
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: module.id, moduleName: module.name, title: title, category: category, seriesName: series, content: content, mediaJSON: media, isEditable: true))
        let workspace = LampWritingWorkspace.url(libraryRootURL: root, writingID: id)
        for name in files {
            let file = workspace.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(Self.long.utf8).write(to: file)
        }
        await model.refreshNow()
        return id
    }

    func delete(_ id: String) async throws {
        try await model.library.deletePersonalDevotional(id: id)
        await model.refreshNow()
    }

    /// How often a page was given the writing, or one of its files.
    func loads(of id: String) -> Int { recording.loads.filter { $0 == id }.count }
    func readsOnMain(of id: String) -> Int {
        recording.workspacesReadOnMain.filter { $0.lastPathComponent == file("", of: id).lastPathComponent }.count
    }

    func file(_ name: String, of id: String) -> URL {
        LampWritingWorkspace.url(libraryRootURL: root, writingID: id).appendingPathComponent(name)
    }
}

@MainActor
private final class WritingWindow {
    let library: WritingLibrary
    let places = WritingPlaces()
    let commands = CommandPaletteWindows.Host(kind: .library)
    var requested: WritingDestination?
    var newWriting: DevotionalEditorRequest?
    private(set) var editor: LampMeasure.EditorControls?
    /// Every editor drawn since Writing was last entered, by its writing.
    private(set) var opened: [String?] = []
    /// What the editor's first frame showed.
    private(set) var firstDrawn: (markdown: Bool, folds: [String: Bool])?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1400, height: 740),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)

    init(_ library: WritingLibrary) {
        self.library = library
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.showOffScreen()
    }

    func close() {
        // What is drawn holds this window by its bindings.
        host.rootView = AnyView(EmptyView())
        editor = nil
        window.contentView = nil
        window.close()
    }

    func enter() {
        forgetEditor()
        opened = []
        library.recording.paneStages = []
        library.recording.editorAppeared = { [weak self] in
            self?.editor = $0
            self?.opened.append($0.writingID)
        }
        library.recording.mountCommitted = { [weak self] _, advance in
            if let self, let editor = self.editor, self.firstDrawn == nil {
                self.firstDrawn = (editor.showsMarkdown(), editor.folds.wrappedValue)
            }
            advance()
        }
        show()
    }

    /// Draws Writing with what is asked of it now, entered or already there.
    func show() {
        host.rootView = AnyView(DevotionalsView(
            requestedWriting: Binding(get: { self.requested }, set: { self.requested = $0 }),
            requestedNewWriting: Binding(get: { self.newWriting }, set: { self.newWriting = $0 }),
            showImporter: {}, openReference: { _ in }, places: places
        ).environmentObject(library.model).environment(\.commandHost, commands).defaultAppStorage(library.temporary.defaults))
    }

    func leave() { host.rootView = AnyView(Color.clear) }
    /// Waits for another editor than the one there.
    func forgetEditor() { editor = nil; firstDrawn = nil; library.recording.mounted = [] }

    private var views: [NSView] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(host)
    }
    var page: WKWebView? { views.compactMap { $0 as? WKWebView }.first { !$0.isHiddenOrHasHiddenAncestor } }
    var markdown: MeasuredTextView? { views.compactMap { $0 as? MeasuredTextView }.first { $0.measure != nil } }
    var table: NSTableView? { views.compactMap { $0 as? NSTableView }.first }
    /// The list's first row is its heading.
    var writingsListed: Int { (table?.numberOfRows ?? 0) - 1 }
    var isMounted: Bool { editor != nil && library.recording.mounted.contains(.details) }
    func layOut() { host.layoutSubtreeIfNeeded() }
}

extension TipTapReviewMarksPageTests {
    private func withLibrary(_ body: (WritingLibrary) async throws -> Void) async throws {
        let library = try WritingLibrary()
        defer { library.remove() }
        try await body(library)
    }

    private func open(_ id: String?, in window: WritingWindow, files: Int = 0) async throws -> LampMeasure.EditorControls {
        if let id { window.requested = WritingDestination(id: LampExactID(id)) }
        return try await comeBack(to: window, files: files)
    }

    private func comeBack(to window: WritingWindow, files: Int = 0) async throws -> LampMeasure.EditorControls {
        window.enter()
        try await reach("the writing is open") { window.isMounted && (window.page != nil || window.markdown != nil) }
        let editor = try #require(window.editor)
        try await reach("its files are listed") { editor.documentIDs().count >= files }
        return editor
    }

    private func leave(_ window: WritingWindow, _ id: String) async throws {
        window.leave()
        try await reach("the editor lets the writing go") { !WritingChatTurns.isHeld(id) }
    }

    private struct NotReached: Error {}

    /// Waits for `condition`, asked each time the main thread has done all it
    /// was given and drawn it: whatever brings the condition about ends there.
    /// The time limit is only for one that never comes.
    private func reach(_ what: String, _ condition: @escaping @MainActor () -> Bool) async throws {
        let isReached = await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            var observer: CFRunLoopObserver?
            var limit: Timer?
            func end(_ reached: Bool) {
                guard let asked = observer else { return }
                observer = nil
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), asked, .commonModes)
                limit?.invalidate()
                answer.resume(returning: reached)
            }
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
                MainActor.assumeIsolated { if condition() { end(true) } }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            let timer = Timer(timeInterval: 20, repeats: false) { _ in MainActor.assumeIsolated { end(false) } }
            RunLoop.main.add(timer, forMode: .common)
            limit = timer
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        guard !isReached else { return }
        Issue.record("Never reached: \(what)")
        throw NotReached()
    }

    /// Runs `body` with the page's report of what is typed held back. Its
    /// timers are its own again after, however this ends: pages are pooled.
    private func holdingReports(of page: WKWebView, _ body: () async throws -> Void) async throws {
        await holdTimers(page)
        do { try await body() } catch {
            await runHeldTimers(page)
            throw error
        }
        await runHeldTimers(page)
    }

    private func type(_ text: String, in page: WKWebView) async {
        _ = await evaluate(page, "document.querySelector('.ProseMirror').editor.commands.insertContentAt(1, '\(text)'); true")
    }

    private func text(of page: WKWebView?) async -> String? {
        guard let page else { return nil }
        return await evaluate(page, "window.editorAPI.getContent()") as? String
    }

    @Test(arguments: [true, false]) func aWritingComesBackAsItWasLeft(inMarkdown: Bool) async throws {
        try await withLibrary { library in
            let id = try await library.add("A", files: ["Notes.md", "Outline.md"])
            let stored = library.model.devotionals.first { $0.id == id }
            let window = WritingWindow(library), other = WritingWindow(library)
            defer { window.close(); other.close() }
            WritingOpenTally.measurement = library.recording
            let first = try await open(id, in: window, files: 2)
            #expect(try #require(window.firstDrawn) == (false, [:]))
            let opened = (loads: library.loads(of: id), reads: library.readsOnMain(of: id), bodies: library.recording.tally.editorBodies)
            #expect(opened.loads == 1 && opened.reads == 1)

            first.folds.wrappedValue = ["Summary": true, "Publication": false]
            if inMarkdown {
                first.showMarkdown()
                try await reach("the Markdown view") { window.markdown != nil }
            }
            try await leave(window, id)

            library.recording.loads = []
            library.recording.workspacesReadOnMain = []
            library.recording.tally = WritingOpenTally()
            let second = try await comeBack(to: window, files: 2)
            // From its first frame, not put right after it.
            #expect(try #require(window.firstDrawn) == (inMarkdown, ["Summary": true, "Publication": false]))
            #expect(second.showsMarkdown() == inMarkdown && (window.markdown != nil) == inMarkdown)
            // As much work as opening it the first time. The page is given the
            // text behind the Markdown view too, as it always is.
            #expect(library.loads(of: id) == opened.loads)
            #expect(library.readsOnMain(of: id) == opened.reads)
            #expect(library.recording.tally.editorBodies <= opened.bodies)
            #expect(library.model.devotionals.first { $0.id == id } == stored)

            // The other window left it no way at all.
            try await leave(window, id)
            _ = try await open(id, in: other, files: 2)
            #expect(try #require(other.firstDrawn) == (false, [:]))
            #expect(other.page != nil && other.markdown == nil)
        }
    }

    /// Typed in a document's page as the editor goes over to a recovered
    /// copy, and not reported yet: the page is read as it is let go, which
    /// answers after the copy's documents have taken the old ones' place.
    @Test(.timeLimit(.minutes(1))) func wordsTypedInADocumentsPageAsTheEditorFollowsARecoveryAreKept() async throws {
        try await withLibrary { library in
            let model = library.model
            try await model.createEditableModule(kind: .devotional, name: "Study")
            let module = try #require(model.editableModules.first { $0.name == "Study" })
            let id = try await library.add("A", "Its body.", module: (module.id, module.name), files: ["Notes.md"])
            let window = WritingWindow(library)
            defer { window.close(); library.recording.recovered = nil; model.testHeldSave = nil }
            let editor = try await open(id, in: window, files: 1)
            var saving = false, goesOn = false
            model.testHeldSave = {
                saving = true
                while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
                return nil
            }
            let prose = try #require(window.page)
            while await text(of: prose) != "Its body." { try await Task.sleep(for: .milliseconds(25)) }
            await type("And more. ", in: prose)
            try await reach("the save has begun") { saving }
            editor.select(try #require(editor.documentIDs().first))
            while await text(of: window.page)?.hasPrefix("Paragraph 1 ") != true { try await Task.sleep(for: .milliseconds(25)) }
            let page = try #require(window.page)
            try #require(try await model.library.removeEditableModuleDeletedElsewhere(
                id: module.id, kind: .devotional, ifUnchangedSince: nil))
            var recovered = false
            library.recording.recovered = {
                recovered = true
                page.evaluateJavaScript(
                    "document.querySelector('.ProseMirror').editor.commands.insertContentAt(1, 'Late. '); true",
                    completionHandler: nil)
            }
            goesOn = true
            try await reach("the words are kept") { recovered && model.writingRecoveries.textForQuit != nil }
            // Held in memory, as this library keeps no copies on disk.
            let copies = await model.writingRecoveries.copies { [] }
            #expect(copies.map(\.resolvedDocumentPath) == ["Notes.md"])
            #expect(copies.first.map { $0.writingID != id && $0.preview.hasPrefix("Late. Paragraph 1 ") } == true)
        }
    }

    enum MovedPicture: CaseIterable { case copied, missing }

    /// Typed in the writing's page as the editor goes over to a recovered
    /// copy whose text is not quite the writing's: a picture is in another
    /// folder, or, with its file gone, only its caption is left. The page has
    /// reported none of it, and may answer only later.
    @Test(.timeLimit(.minutes(1)), arguments: MovedPicture.allCases, [false, true])
    func wordsTypedInThePageAsARecoveryChangesItsPictureAreStored(_ picture: MovedPicture, late: Bool) async throws {
        try await withLibrary { library in
            let model = library.model
            try await model.createEditableModule(kind: .devotional, name: "Study")
            let module = try #require(model.editableModules.first { $0.name == "Study" })
            let id = UUID().uuidString
            if picture == .copied {
                let folder = try #require(LampPortableDevotionalMedia.folderURL(rootURL: library.root, scope: .devotional, ownerID: id))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("a picture".utf8).write(to: folder.appendingPathComponent("map.png"))
            }
            let link = picture == .copied ? "lamp-media://\(id)/map.png" : "media/map"
            try await library.add(
                "A", "Its body.\n\n![A map](\(link))", id: id, module: (module.id, module.name),
                media: picture == .copied ? nil : #"[{"id":"map","type":"image","filename":"map.png","mimeType":"image/png"}]"#)
            let window = WritingWindow(library)
            defer { window.close(); library.recording.recovered = nil }
            let editor = try await open(id, in: window)
            let page = try #require(window.page)
            let owner = try #require((page as? TipTapWebView)?.page?.owner)
            while await text(of: page)?.hasPrefix("Its body.") != true { try await Task.sleep(for: .milliseconds(25)) }
            let hold = PageHold()
            defer { hold.letGo() }
            try await holdingReports(of: page) {
                await type("And more. ", in: page)
                try #require(try await model.library.removeEditableModuleDeletedElsewhere(
                    id: module.id, kind: .devotional, ifUnchangedSince: nil))
                var recovered = false
                library.recording.recovered = {
                    recovered = true
                    #expect(owner.relinking?() != nil, "nothing is drawn of the copy yet")
                    page.evaluateJavaScript(
                        "document.querySelector('.ProseMirror').editor.commands.insertContentAt(1, 'Late. '); true",
                        completionHandler: nil)
                    if late { hold.hold(page) }
                }
                editor.save()
                try await reach("the copy is drawn") { recovered && owner.relinking?() == nil && hold.isHeld == late }
                hold.letGo()
                let copy = try #require(try await model.library.personalDevotionals().first)
                #expect(copy.id != id)
                let after = picture == .copied ? "![A map](lamp-media://\(copy.id)/map.png)" : "A map"
                editor.save()
                try await reach("the words are taken") { editor.text() == "Late. And more. Its body.\n\n" + after }
                #expect(await text(of: page) == LampPortableDevotionalMedia.editorMarkdown(from: editor.text()))
                // And what it says next is said of the copy.
                await type("Last. ", in: page)
                editor.save()
                let whole = "Last. Late. And more. Its body.\n\n" + after
                try await reach("the next words are taken") { editor.text() == whole }
                while try await model.library.heldWriting(id: copy.id)?.displayMarkdown != whole {
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
        }
    }

    /// The side is then as it is under the assistant: the details, or
    /// nothing where they were closed.
    @Test(arguments: [true, false]) func theAssistantStaysClosedOnTheWayBack(withDetails: Bool) async throws {
        try await withLibrary { library in
            library.temporary.defaults.set(withDetails, forKey: "devotional.editor.showsDetails")
            let id = try await library.add("A")
            let window = WritingWindow(library)
            defer { window.close() }
            let editor = try await open(id, in: window)
            #expect(editor.showsDetails() == withDetails)
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
            try await reach("the assistant opens") { window.places.list.layout.assistantIsOpen && library.assistants == 1 }
            #expect(editor.showsAssistant() && !editor.showsDetails())
            try await leave(window, id)
            try await reach("the assistant has gone") { library.assistants == 0 }
            let back = try await comeBack(to: window)
            try await reach("the list is unfolded") { !window.places.list.layout.assistantIsOpen }
            #expect(!back.showsAssistant() && library.assistants == 0)
            #expect(back.showsDetails() == withDetails)
        }
    }

    /// As a chat's row in Chats asks: the assistant shows whatever Writing
    /// had when it was asked for, and only for that writing.
    @Test func aWritingAskedForWithItsAssistantShowsIt() async throws {
        try await withLibrary { library in
            let first = try await library.add("A"), second = try await library.add("B")
            let window = WritingWindow(library)
            defer { window.close() }
            @MainActor func ask(_ id: String, assistant: Bool = true) {
                window.requested = WritingDestination(id: LampExactID(id), showsAssistant: assistant)
            }
            @MainActor func assistantOpens(_ when: String) async throws {
                try await reach("the assistant opens \(when)") {
                    window.places.list.layout.assistantIsOpen && library.assistants == 1 && window.editor?.showsAssistant() == true
                }
            }
            // Writing not shown yet.
            ask(first)
            _ = try await comeBack(to: window)
            try await assistantOpens("with the editor")
            #expect(window.editor?.writingID == first && window.requested == nil)

            // Left, and asked for before its editor has let it go.
            window.leave()
            window.layOut()
            #expect(WritingChatTurns.isHeld(first))
            ask(first)
            _ = try await comeBack(to: window)
            try await assistantOpens("once the editor before has gone")

            // There already, without its assistant.
            try await leave(window, first)
            let there = try await open(first, in: window)
            #expect(!there.showsAssistant())
            let editors = window.opened.count
            ask(first)
            window.show()
            try await assistantOpens("in the editor there")
            #expect(window.opened.count == editors && window.requested == nil)

            // There still, with another chosen a moment before.
            try await leave(window, first)
            _ = try await open(first, in: window)
            let before = window.opened.count
            ask(second, assistant: false)
            window.show()
            window.layOut()
            try #require(window.requested == nil && window.opened.count == before)
            ask(first)
            window.show()
            try await assistantOpens("in the editor that never went")
            #expect(window.opened.count == before, "\(window.opened)")

            // Another there, first asked for alone.
            window.forgetEditor()
            ask(second, assistant: false)
            window.show()
            try await reach("the second is open") { window.isMounted && window.editor?.writingID == second }
            try await reach("no assistant is left") { library.assistants == 0 && !window.places.list.layout.assistantIsOpen }
            #expect(window.editor?.showsAssistant() == false)
            window.forgetEditor()
            ask(first)
            window.show()
            try await reach("the first is open") { window.isMounted && window.editor?.writingID == first }
            try await assistantOpens("in another writing's place")
        }
    }

    /// Read here while another window has it, it is edited here once that one
    /// lets it go, which nobody asked to see the assistant of by then.
    @Test func aWritingAskedForWithItsAssistantButReadHereForgetsTheAssistant() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let window = WritingWindow(library), other = WritingWindow(library)
            defer { window.close(); other.close() }
            _ = try await open(id, in: other)
            window.requested = WritingDestination(id: LampExactID(id), showsAssistant: true)
            library.recording.paneStages = []
            window.enter()
            try await reach("the writing is read here") {
                window.requested == nil && library.recording.paneStages.last == .editor
            }
            #expect(window.editor == nil && library.assistants == 0)
            try await leave(other, id)
            try await reach("it is edited here") { window.isMounted && window.editor?.writingID == id }
            window.layOut()
            #expect(window.editor?.showsAssistant() == false && library.assistants == 0)
        }
    }

    @Test func aWritingAskedForWithItsAssistantLeavesADraftAsAnyRequestDoes() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let window = WritingWindow(library)
            defer { window.close() }
            window.newWriting = DevotionalEditorRequest()
            _ = try await comeBack(to: window)
            let page = try #require(window.page)
            try await holdingReports(of: page) {
                await type("A draft", in: page)
                window.forgetEditor()
                window.requested = WritingDestination(id: LampExactID(id), showsAssistant: true)
                window.show()
                try await reach("the writing is open") { window.isMounted && window.editor?.writingID == id }
                try await reach("the draft is saved") { library.model.devotionals.count == 2 }
            }
            try await reach("the assistant opens") { library.assistants == 1 && window.editor?.showsAssistant() == true }
            #expect(library.model.devotionals.first { $0.id != id }?.content.hasPrefix("A draft") == true)
        }
    }

    @Test func aWritingAskedForWithItsAssistantOpensWithoutItWhereAIIsOff() async throws {
        try await withLibrary { library in
            library.temporary.defaults.set(false, forKey: AIFeatures.key)
            let id = try await library.add("A")
            let window = WritingWindow(library)
            defer { window.close() }
            window.requested = WritingDestination(id: LampExactID(id), showsAssistant: true)
            let editor = try await comeBack(to: window)
            #expect(!editor.showsAssistant())
            window.requested = WritingDestination(id: LampExactID(id), showsAssistant: true)
            window.show()
            try await reach("the request is taken") { window.requested == nil }
            window.layOut()
            #expect(!editor.showsAssistant() && library.assistants == 0 && !window.places.list.layout.assistantIsOpen)
        }
    }

    /// Asked by a row or a control drawn before: the editor asks its own state.
    @Test func anEditorDoesOnlyWhatItCanNow() async throws {
        try await withLibrary { library in
            let id = try await library.add("A", files: ["Notes.md"])
            let window = WritingWindow(library)
            defer { window.close() }
            let editor = try await open(id, in: window, files: 1)
            try await reach("the menus have it") { window.commands.editor?.menuWriting(.panes)?.isEditing == true }
            let chrome = try #require(window.commands.editor), file = try #require(editor.documentIDs().first)
            #expect(chrome.choose("writing.file.\(file)"))
            #expect(editor.tabs().front == file)
            #expect(chrome.choose("writing.file.gone.md"))
            #expect(editor.tabs().front == file)
            #expect(chrome.choose("writing.file."))
            #expect(editor.tabs().front == nil)

            #expect(chrome.choose("view.writingAssistant"))
            try await reach("the assistant opens") { editor.showsAssistant() }
            library.temporary.defaults.set(false, forKey: AIFeatures.key)
            try await reach("it goes with AI") { !editor.showsAssistant() }
            #expect(chrome.choose("view.writingAssistant"))
            #expect(!editor.showsAssistant())
        }
    }

    @Test func wordsTypedOnTheWayOutAreKeptAndShown() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let window = WritingWindow(library)
            defer { window.close() }
            let editor = try await open(id, in: window)
            let page = try #require(window.page)
            try await holdingReports(of: page) {
                await type("Typed last. ", in: page)
                #expect(editor.text() == WritingLibrary.long, "the page has said nothing of it yet")
                try await leave(window, id)
            }
            #expect(library.model.devotionals.first { $0.id == id }?.content.hasPrefix("Typed last. ") == true)
            _ = try await comeBack(to: window)
            #expect(await text(of: window.page)?.hasPrefix("Typed last. Paragraph 1 ") == true)
        }
    }

    @Test func aWritingDeletedMeanwhileGivesWayToTheFirst() async throws {
        try await withLibrary { library in
            let kept = try await library.add("Kept")
            let gone = try await library.add("Gone")
            let window = WritingWindow(library)
            defer { window.close() }
            let left = try await open(gone, in: window)
            left.folds.wrappedValue["Summary"] = true
            left.showMarkdown()
            try await reach("the Markdown view") { window.markdown != nil }
            try await leave(window, gone)
            #expect(window.places.place(of: gone, in: "personal-devotionals")?.showsMarkdown == true)
            try await library.delete(gone)
            let editor = try await comeBack(to: window)
            // Nothing of how the other was left.
            #expect(editor.writingID == kept)
            #expect(window.markdown == nil && editor.folds.wrappedValue.isEmpty)
        }
    }

    @Test(arguments: [true, false]) func aNewWritingFirstSavedOnTheWayOutIsComeBackTo(fromElsewhere: Bool) async throws {
        try await withLibrary { library in
            let first = try await library.add("A first row")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(first, in: window)
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: first)
            try await reach("the assistant opens") { window.places.list.layout.assistantIsOpen && library.assistants == 1 }
            WritingOpenTally.measurement = library.recording
            if fromElsewhere { try await leave(window, first) }
            window.newWriting = DevotionalEditorRequest()
            if fromElsewhere {
                _ = try await comeBack(to: window)
            } else {
                window.forgetEditor()
                library.recording.loads = []
                window.show()
                // The page is the first writing's until it is given another text.
                try await reach("the new writing is open") {
                    window.isMounted && window.page != nil && !WritingChatTurns.isHeld(first) && !library.recording.loads.isEmpty
                }
                #expect(await text(of: window.page) == "")
            }
            #expect(!window.places.list.layout.assistantIsOpen)
            let page = try #require(window.page)
            try await holdingReports(of: page) {
                await type("A new one", in: page)
                #expect(window.editor?.text() == "" && library.model.devotionals.count == 1, "nothing is saved until it is left")
                window.leave()
                try await reach("its first save") { library.model.devotionals.count == 2 }
            }
            let id = try #require(library.model.devotionals.first { $0.content == "A new one" }?.id)
            try await reach("it is let go") { !WritingChatTurns.isHeld(id) }
            #expect(window.requested == nil)
            let editor = try await comeBack(to: window)
            #expect(editor.writingID == id)
            #expect(window.places.newWriting == nil)
        }
    }

    /// Its first save is made, but Writing has not been told its id yet.
    @Test func aNewWritingLeftAsItIsSavedIsComeBackTo() async throws {
        try await withLibrary { library in
            try await library.add("A first row")
            let window = WritingWindow(library)
            defer { window.close() }
            window.newWriting = DevotionalEditorRequest()
            _ = try await comeBack(to: window)
            library.recording.firstSaved = { window.leave() }
            await type("A new one", in: try #require(window.page))
            try await reach("it is saved, and left") { library.model.devotionals.count == 2 && window.table == nil }
            let id = try #require(library.model.devotionals.first { $0.content == "A new one" }?.id)
            try await reach("it is let go") { !WritingChatTurns.isHeld(id) }
            #expect(window.places.left == nil && window.places.known == nil)
            #expect(try await comeBack(to: window).writingID == id)
            #expect(window.places.newWriting == nil)
        }
    }

    /// Holds what waits on it until it is let go.
    @MainActor
    private final class Held {
        private(set) var isWaiting = false
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0); isWaiting = true }
        }

        func letGo() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// Come back to while its first save still runs, a new writing is opened
    /// once it is saved, and nothing in its place before then.
    @Test(arguments: ["waiting", "left again", "chose another", "started another", "the save fails"])
    func aNewWritingIsComeBackToOnceItsFirstSaveIsMade(meanwhile: String) async throws {
        try await withLibrary { library in
            let first = try await library.add("A first row")
            let window = WritingWindow(library)
            defer { window.close() }
            let save = Held()
            defer { save.letGo() }
            let fails = meanwhile == "the save fails"
            library.recording.beforeFirstSave = {
                await save.wait()
                if fails { throw CocoaError(.fileWriteUnknown) }
            }
            window.newWriting = DevotionalEditorRequest()
            _ = try await comeBack(to: window)
            let page = try #require(window.page)
            try await holdingReports(of: page) {
                await type("A new one", in: page)
                window.leave()
                try await reach("its first save begins") { save.isWaiting }
            }
            for _ in 0..<(meanwhile == "left again" ? 2 : 1) {
                window.leave()
                try await reach("Writing is left") { window.table == nil }
                window.enter()
                try await reach("the pane has taken up what to open") { library.recording.paneStages.last == .editor }
                try await reach("and is drawn") { window.writingsListed == 1 }
            }
            #expect(window.opened.isEmpty && library.model.devotionals.count == 1)
            #expect(window.places.newWriting != nil)
            switch meanwhile {
            case "chose another":
                window.table?.selectRowIndexes([1], byExtendingSelection: false)
                try await reach("the first is open") { window.isMounted }
                #expect(window.places.newWriting == nil, "for good, whatever is chosen after")
            case "started another":
                window.newWriting = DevotionalEditorRequest()
                window.show()
                try await reach("another new one is open") { window.isMounted }
                #expect(window.places.newWriting == nil)
            case "the save fails":
                save.letGo()
                try await reach("the first is open") { window.isMounted }
                #expect(window.opened == [first] && library.model.devotionals.count == 1)
                #expect(window.places.newWriting == nil && window.requested == nil)
                return
            default: break
            }
            save.letGo()
            try await reach("it is saved") { library.model.devotionals.count == 2 && window.writingsListed == 2 }
            let id = try #require(library.model.devotionals.first { $0.content == "A new one" }?.id)
            if ["chose another", "started another"].contains(meanwhile) {
                try await reach("it is let go") { !WritingChatTurns.isHeld(id) }
                let isFirst = meanwhile == "chose another"
                #expect(window.opened == (isFirst ? [first] : [nil]))
                // Listed after the first. Nothing is chosen for a new one.
                #expect(window.table?.selectedRow == (isFirst ? 1 : -1))
            } else {
                try await reach("it is open") { window.isMounted }
                #expect(window.opened == [id])
            }
            #expect(window.places.newWriting == nil && window.requested == nil)
        }
    }

    /// Nothing was typed, so no save is coming.
    @Test func anEmptyNewWritingGivesWayToTheFirst() async throws {
        try await withLibrary { library in
            let first = try await library.add("A first row")
            let window = WritingWindow(library)
            defer { window.close() }
            window.newWriting = DevotionalEditorRequest()
            _ = try await comeBack(to: window)
            window.leave()
            try await reach("Writing is left") { window.table == nil }
            #expect(try await comeBack(to: window).writingID == first)
            #expect(library.model.devotionals.count == 1 && window.places.newWriting == nil)
        }
    }

    /// Moved to another module, or another writing there with its id: how
    /// this one was left says nothing of that.
    @Test func aWritingRemadeInAnotherModuleIsNotGivenTheOldOnesPlace() async throws {
        try await withLibrary { library in
            let study = try await library.model.library.createEditableModule(kind: .devotional, name: "Study")
            let id = try await library.add("A")
            let window = WritingWindow(library)
            defer { window.close() }
            let left = try await open(id, in: window)
            left.folds.wrappedValue["Summary"] = true
            left.showMarkdown()
            try await reach("the Markdown view") { window.markdown != nil }
            try await leave(window, id)
            try await library.delete(id)
            try await library.add("A", id: id, module: (study.id, study.name))
            let editor = try await comeBack(to: window)
            #expect(editor.writingID == id)
            #expect(try #require(window.firstDrawn) == (false, [:]))
            #expect(window.markdown == nil && !editor.showsMarkdown())
        }
    }

    @Test func aCategoryWithNoWritingLeftIsNoFilter() async throws {
        try await withLibrary { library in
            let study = try await library.add("A study", category: "study")
            for away in [true, false] {
                let sermon = try await library.add("A sermon", category: "sermon")
                let window = WritingWindow(library)
                defer { window.close() }
                _ = try await open(sermon, in: window)
                window.places.list.filters.category = "sermon"
                try await reach("the list is filtered") { window.writingsListed == 1 }
                if away {
                    try await leave(window, sermon)
                    try await library.delete(sermon)
                    let editor = try await comeBack(to: window)
                    #expect(editor.writingID == study)
                } else {
                    // Made a study in place.
                    try await library.add("A sermon", id: sermon, category: "study")
                    try await reach("both are listed") { window.writingsListed == 2 }
                }
                #expect(window.places.list.filters.category == nil)
                try await leave(window, away ? study : sermon)
            }
        }
    }

    /// Read here, it has no assistant to fold the list for.
    @Test func theListIsNotFoldedForAWritingOpenInAnotherWindow() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let window = WritingWindow(library), other = WritingWindow(library)
            defer { window.close(); other.close() }
            _ = try await open(id, in: window)
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
            try await reach("the assistant opens") { window.places.list.layout.assistantIsOpen && library.assistants == 1 }
            try await leave(window, id)
            _ = try await open(id, in: other)
            window.enter()
            try await reach("the list is unfolded") { !window.places.list.layout.assistantIsOpen }
            #expect(window.editor == nil && WritingChatTurns.isHeld(id))
        }
    }

    @Test func theListIsShownAsThisWindowLeftIt() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let window = WritingWindow(library), other = WritingWindow(library)
            defer { window.close(); other.close() }
            @MainActor func listIsShown(in window: WritingWindow) -> Bool {
                window.table.map { $0.convert($0.bounds, to: nil).minX >= 0 } ?? false
            }
            _ = try await open(id, in: window)
            try await reach("the list is shown") { listIsShown(in: window) }
            // As the list's button in another window does.
            library.temporary.defaults.set(false, forKey: "writing.showsList")
            window.layOut()
            #expect(listIsShown(in: window))
            try await leave(window, id)
            _ = try await comeBack(to: window)
            #expect(listIsShown(in: window))
            try await leave(window, id)
            _ = try await open(id, in: other)
            #expect(!listIsShown(in: other))
        }
    }

    /// As it is for one edited with the list beside it: the search stays, and
    /// so does the writing, whether or not it is still in the list.
    @Test(arguments: [true, false]) func aSearchIsKeptWithItsWriting(stillAnswers: Bool) async throws {
        try await withLibrary { library in
            let id = try await library.add("A", "A body with grace in it")
            try await library.add("B", "And grace again")
            try await library.add("C", "Words")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(id, in: window)
            window.places.list.filters.query = "grace"
            try await reach("the bodies are read") { window.writingsListed == 2 }
            try await leave(window, id)
            try await library.add("A", stillAnswers ? "A body with grace in it still" : "A body without", id: id)
            let search = Held()
            defer { search.letGo() }
            library.recording.beforeBodySearch = { await search.wait() }
            #expect(try await comeBack(to: window).writingID == id)
            try await reach("the search begins") { search.isWaiting }
            #expect(window.places.list.filters.query == "grace" && window.writingsListed == 2)
            search.letGo()
            try await reach("the bodies are read again") {
                window.places.list.bodyMatches?.revision == library.model.devotionalsRevision
            }
            try await reach("the list follows the search") { window.writingsListed == (stillAnswers ? 2 : 1) }
            #expect(window.places.list.filters.query == "grace" && window.opened == [id])
            #expect(await text(of: window.page)?.hasPrefix("A body with") == true)
        }
    }

    /// Open beside a search and a filter that don't find it, and so not in
    /// the list to begin with.
    @Test func aWritingTheListLeavesOutIsComeBackToWithTheListAsItWas() async throws {
        try await withLibrary { library in
            let id = try await library.add("A", "Words", category: "study")
            try await library.add("B", "A body with grace in it", category: "sermon")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(id, in: window)
            window.places.list.filters.query = "grace"
            window.places.list.filters.category = "sermon"
            try await reach("the list is filtered") { window.writingsListed == 1 }
            let left = window.places.list.filters
            for _ in 0..<2 {
                try await leave(window, id)
                #expect(window.requested == nil, "coming back is no request")
                #expect(try await comeBack(to: window).writingID == id)
                #expect(window.places.list.filters == left && window.writingsListed == 1 && window.opened == [id])
            }
        }
    }

    /// Nobody filtered anew: a filter that follows its series leaves the
    /// writing come back to alone, and one whose series is gone goes.
    @Test func aFilterThatFollowsItsSeriesOpensNoOtherWriting() async throws {
        try await withLibrary { library in
            let id = try await library.add("A")
            let other = try await library.add("B", series: "Romans")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(id, in: window)
            window.places.list.filters.series = "Romans"
            try await reach("the list is filtered") { window.writingsListed == 1 }
            try await leave(window, id)
            try await library.add("B", id: other, series: "ROMANS")
            #expect(try await comeBack(to: window).writingID == id)
            #expect(window.places.list.filters.series == "ROMANS" && window.opened == [id])

            // And while it is still waited for.
            try await leave(window, id)
            let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil, store: nil)
            defer { hold.release(leaving: nil) }
            window.enter()
            try await reach("it is waited for") {
                library.recording.paneStages.last == .editor && window.writingsListed == 1
            }
            try await library.add("B", id: other, series: "romans")
            try await reach("the filter follows") { window.places.list.filters.series == "romans" }
            hold.release(leaving: nil)
            try await reach("it is open") { window.isMounted }
            #expect(window.opened == [id])

            try await leave(window, id)
            try await library.delete(other)
            window.places.left = nil
            #expect(try await comeBack(to: window).writingID == id)
            #expect(window.places.list.filters.series == nil && window.opened == [id])
        }
    }

    @Test func theListsPlaceIsItsOwnTables() {
        final class Rows: NSObject, NSTableViewDataSource {
            var count = 40
            func numberOfRows(in tableView: NSTableView) -> Int { count }
        }
        func table(_ rows: Rows) -> (NSScrollView, NSTableView) {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200)), table = NSTableView()
            table.addTableColumn(NSTableColumn(identifier: .init("c")))
            table.dataSource = rows
            scroll.documentView = table
            return (scroll, table)
        }
        let rows = Rows(), sidebar = table(Rows()), own = table(rows)
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        split.isVertical = true
        let detail = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        split.addArrangedSubview(sidebar.0)
        split.addArrangedSubview(detail)
        let window = NSWindow(contentRect: split.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = split
        // Where a folded list lies: over the sidebar.
        let list = WritingListState(), finder = WritingListScroll.Finder(frame: NSRect(x: -200, y: 0, width: 200, height: 200))
        finder.list = list
        detail.addSubview(finder)
        finder.layout()
        #expect(list.table == nil, "the sidebar was taken for the list")
        detail.addSubview(own.0)
        finder.layout()
        #expect(list.table === own.1)

        let clip = own.0.contentView
        own.1.scrollRowToVisible(30)
        let place = clip.bounds.minY
        #expect(place > 0)
        // Left again before its rows come, it is still held.
        list.leave()
        rows.count = 0
        own.1.reloadData()
        own.1.layoutSubtreeIfNeeded()
        clip.scroll(to: .zero)
        list.leave()
        rows.count = 40
        own.1.reloadData()
        list.scrollBack()
        #expect(clip.bounds.minY == place)
        // Filtered anew, there are other rows.
        list.leave()
        clip.scroll(to: .zero)
        list.filters.query = "grace"
        list.scrollBack()
        #expect(clip.bounds.minY == 0)
    }

    /// Come back to while its last editor still holds it, it is waited for,
    /// though the search lands meanwhile and no longer finds it.
    @Test func aWritingStillHeldIsWaitedForAsTheSearchLands() async throws {
        try await withLibrary { library in
            let id = try await library.add("A", "A body with grace in it")
            try await library.add("B", "And grace again")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(id, in: window)
            window.places.list.filters.query = "grace"
            try await reach("the bodies are read") { window.writingsListed == 2 }
            try await leave(window, id)
            try await library.add("A", "A body without", id: id)
            let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil, store: nil)
            defer { hold.release(leaving: nil) }
            window.enter()
            try await reach("the search lands") {
                window.places.list.bodyMatches?.revision == library.model.devotionalsRevision
                    && window.writingsListed == 1 && library.recording.paneStages.last == .editor
            }
            #expect(window.opened.isEmpty && window.editor == nil)
            hold.release(leaving: nil)
            try await reach("it is open") { window.isMounted }
            #expect(window.opened == [id] && window.places.list.filters.query == "grace")
        }
    }

    /// With no writing to come back to, or one deleted since, the first is
    /// the first the search finds now.
    @Test(arguments: [true, false]) func aSearchThatNoLongerHoldsOpensNoWriting(leftIsDeleted: Bool) async throws {
        try await withLibrary { library in
            let old = try await library.add("A", "A body with grace in it")
            let new = try await library.add("B", "Words")
            let left = try await library.add("C", "And grace again")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(left, in: window)
            window.places.list.filters.query = "grace"
            try await reach("the bodies are read") { window.writingsListed == 2 }
            if leftIsDeleted {
                try await leave(window, left)
            } else {
                window.newWriting = DevotionalEditorRequest()
                window.show()
                try await reach("the new writing is open") { window.opened == [left, nil] && window.isMounted }
                window.leave()
                try await reach("Writing is left") { window.table == nil && window.places.newWriting == nil }
            }
            try await library.add("A", "Words", id: old)
            try await library.add("B", "A body with grace in it", id: new)
            try await library.delete(left)
            let search = Held()
            defer { search.letGo() }
            library.recording.beforeBodySearch = { await search.wait() }
            window.enter()
            try await reach("the pane has taken up what to open") {
                library.recording.paneStages.last == .editor && search.isWaiting
            }
            #expect(window.opened.isEmpty)
            search.letGo()
            try await reach("the one it finds is open") { window.isMounted }
            #expect(window.opened == [new] && window.writingsListed == 1)
        }
    }

    @Test func theListComesBackAsItWasLeft() async throws {
        try await withLibrary { library in
            for i in 10..<70 { try await library.model.library.savePersonalDevotional(LampDevotional(
                id: UUID().uuidString, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Row \(i)", content: i % 2 == 0 ? "A body with grace in it" : "Words", isEditable: true)) }
            let id = try await library.add("Row 40b", "And grace again")
            let window = WritingWindow(library)
            defer { window.close() }
            _ = try await open(id, in: window)
            window.places.list.filters.query = "grace"
            try await reach("the bodies are read") { window.table?.numberOfRows == 32 }
            window.places.list.width = 300
            window.layOut()
            let table = try #require(window.table)
            table.scrollRowToVisible(31)
            table.scrollRowToVisible(14)
            let clip = try #require(table.enclosingScrollView?.contentView)
            clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: 14).minY + 7))
            try await leave(window, id)

            let searches = library.recording.bodySearches
            let editor = try await comeBack(to: window)
            let back = try #require(window.table)
            #expect(back !== table)
            try await reach("the list is scrolled back") {
                back.enclosingScrollView?.contentView.bounds.minY == back.rect(ofRow: 14).minY + 7
            }
            #expect(editor.writingID == id)
            // Found by its body alone, so still in the list as it is chosen.
            #expect(window.places.list.filters.query == "grace" && back.numberOfRows == 32)
            #expect(back.frame.width <= 300)
            #expect(library.recording.bodySearches == searches, "nothing changed, so the last still holds")

            // Its module gone while another section is shown, and the writing
            // with it: the first row left opens, not an empty list.
            try await leave(window, id)
            window.places.left = nil
            window.places.list.filters.module = "no-such-module"
            _ = try await comeBack(to: window)
            #expect(window.places.list.filters.module == nil)
        }
    }
}
#endif
