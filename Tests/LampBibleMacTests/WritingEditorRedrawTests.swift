import AppKit
import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

/// What draws the writing editor again, and what draws only a small part of
/// it. Every drawing of the whole editor costs a frame or more on a long
/// writing, and the autosave, the count, a change of style under the caret
/// and every save of the library's list each drew all of it while the writer
/// typed on. Each test hosts a small view built the way the editor is, and
/// counts the drawings of each part.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct WritingEditorRedrawTests {
    /// Each part's drawings, by name.
    final class Drawings {
        var counts: [String: Int] = [:]
        func note(_ part: String) { counts[part, default: 0] += 1 }
        func of(_ part: String) -> Int { counts[part] ?? 0 }
    }

    private func window(showing view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.showOffScreen()
        return window
    }

    /// Waits until `condition` holds, however long the machine takes: the
    /// suite's time limit is the only bound. Each pass asks the window to lay
    /// out, so SwiftUI's update runs as soon as the main thread is free.
    private func waitUntil(_ window: NSWindow, _ condition: () -> Bool) async throws {
        while !condition() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    // MARK: - A scope of its own

    @MainActor @Observable
    final class Box {
        var value = 0
    }

    struct ScopeHost: View {
        let box: Box
        let drawings: Drawings

        var body: some View {
            let _ = drawings.note("host")
            OwnObservationScope {
                let _ = drawings.note("scope \(box.value)")
                Text("\(box.value)")
            }
        }
    }

    /// What a scope reads is the scope's to watch: a change to it draws the
    /// scope, not the view around it. The editor's format bar is drawn in
    /// one, so the caret moving into a bold word draws only the format bar.
    @Test func aChangeReadInsideAscopeDrawsOnlyTheScope() async throws {
        let drawings = Drawings()
        let box = Box()
        let window = window(showing: ScopeHost(box: box, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("scope 0") == 1 }
        box.value = 1
        try await waitUntil(window) { drawings.of("scope 1") == 1 }
        #expect(drawings.of("host") == 1, "the view around the scope was drawn \(drawings.of("host")) times")
    }

    // MARK: - The library, read in a view of its own

    struct LibraryHolder: View {
        let model: LibraryModel
        let drawings: Drawings

        var body: some View {
            let _ = drawings.note("holder")
            LibraryReading(\.selectedVerseReference) { reference in
                let _ = drawings.note("reading \(reference.map(String.init) ?? "none")")
                Text(reference.map(String.init) ?? "none")
            }
        }
    }

    private func model() async throws -> (LibraryModel, URL, TemporaryDefaults) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-redraw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let temporary = TemporaryDefaults("lamp.redraw.")
        let defaults = temporary.defaults
        return (LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil), root, temporary)
    }

    /// A view that holds the library without watching it is not drawn when
    /// the library changes, and the value it reads through `LibraryReading`
    /// still follows the library.
    @Test func aLibraryReadingFollowsTheLibraryAndItsHolderIsLeftAlone() async throws {
        let (model, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let drawings = Drawings()
        let window = window(showing: LibraryHolder(model: model, drawings: drawings).environmentObject(model))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reading none") == 1 }
        model.focusVerse(1_001_001)
        try await waitUntil(window) { drawings.of("reading 1001001") == 1 }
        #expect(drawings.of("holder") == 1, "the holder was drawn \(drawings.of("holder")) times")
    }

    // MARK: - The editor itself

    /// Two copies of the editor for the same writing in the same library are
    /// the same editor, whatever each made as starting values for its state;
    /// another writing, or another library, is not.
    @Test func editorsCompareByTheirWritingAndLibraryAlone() async throws {
        let (model, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let (other, otherRoot, otherTemporary) = try await self.model()
        defer { otherTemporary.remove() }
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let request = DevotionalEditorRequest(devotionalID: "advent")
        #expect(DevotionalEditorView(request: request, model: model) == DevotionalEditorView(request: request, model: model))
        #expect(DevotionalEditorView(request: request, model: model) != DevotionalEditorView(
            request: DevotionalEditorRequest(devotionalID: "lent"), model: model
        ))
        #expect(DevotionalEditorView(request: request, model: model) != DevotionalEditorView(request: request, model: other))
        // One id spelled composed and decomposed: two writings to the library.
        #expect(DevotionalEditorView(
            request: DevotionalEditorRequest(devotionalID: "caf\u{E9}"), model: model
        ) != DevotionalEditorView(request: DevotionalEditorRequest(devotionalID: "cafe\u{301}"), model: model))
    }

    private func source(_ file: String, in folder: String = "LampBibleMac/Library") throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/\(folder)/\(file)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A type's declaration in `source`, to its closing brace.
    private func declaration(of name: String, in source: String) throws -> Substring {
        let start = try #require(source.range(of: "struct \(name)"), "no \(name)")
        let end = try #require(source.range(of: "\n}\n", range: start.upperBound..<source.endIndex))
        return source[start.upperBound..<end.lowerBound]
    }

    /// The editor watches nothing that changes between keystrokes on its
    /// own: what it shows of the library is each read by a small view, it
    /// is compared by what it is given, and what its status bar and format
    /// bar show is theirs to watch. Read rather than driven, because hosting
    /// the whole editor brings up its page and its workspace.
    @Test func theEditorWatchesNoLibraryAndNoStatusOfItsOwn() throws {
        let source = try source("DevotionalEditorView.swift")
        for name in ["DevotionalEditorView", "WritingEditorWindow"] {
            let body = try declaration(of: name, in: source)
            for wrapper in ["@EnvironmentObject", "@ObservedObject"] {
                #expect(!body.contains(wrapper), "\(name) watches something through \(wrapper)")
            }
        }
        #expect(
            try declaration(of: "WritingEditor:", in: source).contains(".equatable()"),
            "the editor is compared by SwiftUI's own compare, at which it always differs from itself"
        )
        let editor = try declaration(of: "DevotionalEditorView", in: source)
        for state in ["saveState", "savedFields", "putBackOwed", "statistics", "selectedWordCount"] {
            #expect(!editor.contains("@State private var \(state)"), "\(state) is the editor's own state again")
        }
        #expect(editor.contains("OwnObservationScope { visualFormattingToolbar }"))
    }

    /// Lamp closes an editor on its own nowhere (decision 9): only the
    /// writer's Close on a writing deleted elsewhere, and a Delete here
    /// (decision 11), move it on. A held save has one place that decides,
    /// and is never refused for a deletion; nothing outside an editor asks
    /// what it holds. The marks, looks and questions that did are gone.
    /// An ask of what is stored learns of a newer copy that came in while
    /// it waited by counting keeps, and every keep is counted: the one a
    /// save starts as well as the one a newer copy coming in starts. A
    /// keep that finished leaves the editor clean, and the synced copy
    /// would go in place of the writer's edits.
    @Test func everyKeepIsCountedForWhatIsStored() throws {
        let editor = try source("DevotionalEditorView.swift")
        let start = try #require(editor.range(of: "private func keepEditsNow() async {"))
        let body = editor[start.upperBound...].prefix(400)
        #expect(body.contains("keepsBegun += 1"))
        #expect(editor.components(separatedBy: "keepsBegun += 1").count == 2)
        #expect(editor.contains("keepsBegun != keepsBefore"))
        // From the ask, before its first wait.
        let ask = try #require(editor.range(of: "private func storeForReader() async -> WritingStored {"))
        let firstWait = try #require(editor.range(of: "await ", range: ask.upperBound..<editor.endIndex))
        #expect(editor[ask.upperBound..<firstWait.lowerBound].contains("let keepsBefore = keepsBegun"))
        // And a keep made on the way out is said as the hold is given up.
        // As does one running as it leaves.
        #expect(editor.contains("let kept = keepingAtLeaving || keepsBegun != keepsAtLeaving"))
        #expect(editor.contains("release(leaving: kept ? .newerCopy : leavingVerdict)"))
    }

    @Test func noEditorClosesOnItsOwnAndNothingAsksWhatItHolds() throws {
        let editor = try source("DevotionalEditorView.swift")
        #expect(editor.components(separatedBy: "model.saveHeldWriting(").count == 2)
        #expect(!editor.contains("ifNotNewerThan"), "a held save that bypasses the model's decision")
        // Its own row, by exact id: an installed writing can share the id.
        #expect(!editor.contains(".id == identifier"), "a loose match for the editor's own row")
        #expect(editor.components(separatedBy: "done?.gone?()").count == 3, "an editor closed by something else")
        #expect(editor.contains("moduleID: moduleID, deletedHere: isDeletedHere) { done?.gone?() }"))
        let model = try source("LibraryModel.swift"), turns = try source("WritingChatTurns.swift")
        let support = try source("WritingPreviewSupport.swift", in: "LampBibleMacSupport")
        for removed in [
            "writingGone", "keepGoneEdits", "wasDeletedHere", "deletionCountAtLoad", "lookForTheWritingGone",
            "isBusyForTheGoneLook", "keepMayGoOn", "localDelete", "beginDelete", "endDelete",
            "deletingHeldWriting", "answerOfADeleteHere", "writingBeforeADeleteHere", "unsavedEdits",
            "holdsUnsavedEdits", "WritingGoneLook", "WritingKeepGate", "WritingLocalDelete",
        ] {
            #expect(![editor, model, turns, support].contains { $0.contains(removed) }, "\(removed) is back")
        }
        // Core decides a put-back as it writes: never over a copy restored
        // meanwhile, nor after a deletion here.
        #expect(model.contains("self.library.putBackWriting(devotional, heldAt: revision)"))
        // So can the person's save of a document beside it, or one they
        // make there. Each names them, and what core answers is taken.
        #expect(editor.components(separatedBy: "savedBy: documentSaver").count == 3)
        #expect(editor.contains("take(saved.outcome, of:") && editor.contains("take(created.outcome, of:"))
        // Asked for the writing it was made beside, not the copy the editor
        // has followed since.
        #expect(editor.contains(
            "if LampExactID.same(identifier, saved), writingHold?.isReleased == false {\n                status.putBackOwed = UUID()\n"))
        #expect(editor.contains("UnrecordedDocumentSaves.shared.retrySoon(devotional.id)"))
        #expect(editor.contains("await UnrecordedDocumentSaves.shared.retry(identifier)"))
        // Everything it could leave unsaved is counted in one place, which
        // the way out waits on, and is kept if it still lands nowhere.
        #expect(editor.components(separatedBy: "wordsInFlight.begin()").count == 11)
        #expect(editor.contains("await wordsInFlight.settled(within: .seconds(120))\n                "
            + "// Words that landed nowhere by now have only this.\n                keepUnsavedProse(finishing: true)\n                "
            + "await workspace.exit.waitForRecovery()"))
        // Nor does a wait that gave up leave without them.
        #expect(editor.contains(
            "guard await wordsInFlight.settled(within: .seconds(120)) else { return keepUnsavedProse() }"))
        // A document made beside a writing deleted here would go with it.
        #expect(editor.contains("guard !isDeletedHere else { return Self.deletedHere }"))
        // An import's undo asks the editors nothing: plain stores.
        #expect(model.contains("in: LampMacWritingImportStore(library: library),"))
        #expect(model.contains("workspace: LampMacWritingImportWorkspace(libraryRootURL: library.rootURL)\n"))
    }

    /// Each host makes the editor's Done, a new closure each time, in a view
    /// the library's changes do not draw. Made in a view that watches the
    /// library, it drew the whole editor again on every save of the writing.
    /// The toolbar's Done is the section's to make: it draws the toolbar,
    /// not the editor.
    @Test func eachHostMakesDoneWhereTheLibraryDoesNotDrawIt() throws {
        let section = try source("DevotionalsAndQuizzesView.swift")
        let host = try declaration(of: "InPlaceWritingEditor", in: section)
        #expect(host.contains(".environment(\\.writingEditorDone, ") && host.contains("WritingEditorDone("))
        // Given bindings and values only, which SwiftUI compares: a closure
        // from the section is a new one at every save.
        #expect(!host.contains("-> Void\n"), "the host is handed a closure")
        #expect(!host.contains("@EnvironmentObject") && !host.contains("@ObservedObject"))
        #expect(
            section.components(separatedBy: ".environment(\\.writingEditorDone").count == 2,
            "the editor's Done is made outside its host"
        )
        let window = try declaration(of: "WritingEditorWindow", in: try source("DevotionalEditorView.swift"))
        #expect(window.contains("WritingEditorDone("))
        // In place there is no Done: the writer's own writing is always
        // edited there (always-edit plan, decision 1). The window keeps its.
        #expect(section.contains("WritingEditorToolbar(chrome: editorChrome, done: nil, covered: covered)"))
        #expect(!section.contains("Stop editing and read the writing"))
        // Leaving Writing keeps the open writing for the window, so coming
        // back opens it again (always-edit plan, item 6).
        let leaving = try #require(section.range(of: ".onDisappear {"))
        #expect(section[leaving.upperBound...].prefix(1000).contains("places.left = WritingDestination("))
        // A new writing asked for comes first.
        let taking = try #require(section.range(of: "private func startDraft("))
        #expect(section[taking.upperBound...].prefix(400).contains("places.left = nil"))
    }

    /// SwiftUI makes every toolbar item declared inside an editor again with
    /// each writing's editor, so the toolbar is declared by the views that
    /// host it (`WritingEditorChrome`), and opening a writing doesn't pay for
    /// a new one.
    @Test func theHostsDeclareTheEditorsToolbar() throws {
        let editorSource = try source("DevotionalEditorView.swift")
        let editor = try declaration(of: "DevotionalEditorView", in: editorSource)
        #expect(!editor.contains(".toolbar {") && !editor.contains(".toolbar(id:"), "the editor declares a toolbar")
        #expect(try declaration(of: "WritingEditorWindow", in: editorSource).contains("WritingEditorToolbar(chrome:"))
        #expect(try declaration(of: "DevotionalsView", in: try source("DevotionalsAndQuizzesView.swift"))
            .contains("WritingEditorToolbar("))
    }

    @Test func coveredEditorControlsAreDisabledButSteppingRemainsAvailable() throws {
        let toolbar = try declaration(of: "WritingEditorToolbar:", in: source("DevotionalEditorView.swift"))
        for item in ["WritingHistoryButton", "WritingWorkspaceToolbarMenu", "WritingSurfacePicker",
                     "WritingSidePaneToggles", "WritingReviewToolbarControl", "WritingDeckToolbarControl"] {
            #expect(toolbar.contains("\(item)(chrome: chrome).disabled(covered)"))
        }
        let pin = try #require(toolbar.range(of: "RequestStudyPinButton("))
        #expect(toolbar[pin.lowerBound...].prefix(200).contains(".disabled(covered)"))
        let section = try source("DevotionalsAndQuizzesView.swift")
        #expect(section.contains("if toolbar, let open = openWriting ?? selectedDevotional"))
        #expect(section.contains("ToolbarItem { openWritingMenu(open, in: listSections, covered: covered) }"))
        #expect(section.contains("Button(\"Next Writing\", systemImage: \"chevron.right\") { step(forward: true, in: sections) }"))
        #expect(section.contains("Button(\"Previous Writing\", systemImage: \"chevron.left\") { step(forward: false, in: sections) }"))
    }

    // MARK: The writings, published apart from the library

    private func writing(_ id: String, _ title: String, _ content: String) -> LampDevotional {
        LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
            title: title, content: content, isEditable: true
        )
    }

    struct LibraryAndWritings: View {
        let drawings: Drawings
        @EnvironmentObject private var model: LibraryModel

        var body: some View {
            let _ = drawings.note("library")
            OwnObservationScope {
                let shown = model.devotionals.map { "\($0.title): \($0.content)" }.joined(separator: ", ")
                let _ = drawings.note("writings \(shown)")
                Text(shown)
            }
        }
    }

    /// A save of a writing draws what reads the writings, and nothing that
    /// only watches the library. Every autosave puts the saved copy in the
    /// list, and published by the library itself it drew the main window's
    /// root, its reader and its tab bar, though none of them shows a writing.
    @Test func aSaveDrawsWhatReadsTheWritingsAndNotWhatWatchesTheLibrary() async throws {
        let (model, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let drawings = Drawings()
        let window = window(showing: LibraryAndWritings(drawings: drawings).environmentObject(model))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("writings ") == 1 }
        // The first save makes the library's own module for writing, which
        // the library does publish; the ones after it are a writer's.
        _ = try await model.savePersonalDevotional(writing("advent", "Advent", "One."))
        try await waitUntil(window) { drawings.of("writings Advent: One.") == 1 }
        let library = drawings.of("library")
        for words in ["Two.", "Three."] {
            _ = try await model.savePersonalDevotional(writing("advent", "Advent", words))
            try await waitUntil(window) { drawings.of("writings Advent: \(words)") == 1 }
        }
        #expect(drawings.of("library") == library, "the library's watcher was drawn \(drawings.of("library") - library) times")
    }

    /// A shelf as Presentations' is: a lazy stack of fixed entries, each
    /// naming its writing by looking it up in the library as it is drawn.
    /// Beside it, a reading that says when a save has reached the views.
    struct LazyShelf: View {
        let ids: [String]
        let drawings: Drawings
        @EnvironmentObject private var model: LibraryModel

        var body: some View {
            VStack {
                ScrollView {
                    LazyVStack {
                        ForEach(ids, id: \.self) { id in
                            let title = model.devotionals.first { $0.id == id }?.title ?? "nothing"
                            let _ = drawings.note("deck of \(title)")
                            Text(title)
                        }
                    }
                }
                OwnObservationScope {
                    let _ = drawings.note("seen \(model.devotionals.map(\.title).joined(separator: " "))")
                    Color.clear
                }
            }
        }
    }

    /// A row that looks a writing up shows it renamed, though nothing it is
    /// given has changed. Given the same entries, the shelf does not draw
    /// the row again; watched only through whoever made it, it kept the old
    /// title.
    @Test func aLazyRowThatLooksAWritingUpShowsItRenamed() async throws {
        let (model, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.savePersonalDevotional(writing("lent", "Lent", "Ash."))
        let drawings = Drawings()
        let window = window(showing: LazyShelf(ids: ["lent"], drawings: drawings).environmentObject(model))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("deck of Lent") >= 1 }
        _ = try await model.savePersonalDevotional(writing("lent", "Lenten", "Ash."))
        try await waitUntil(window) { drawings.of("seen Lenten") >= 1 }
        // The save has reached the views; a row that follows it is drawn in
        // the same update or the next.
        for _ in 0..<20 where drawings.of("deck of Lenten") == 0 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(drawings.of("deck of Lenten") >= 1, "the row kept the old title")
    }

    /// A row compared by its writing alone. `pass` is the list's, so that
    /// the row's bytes differ each time the list is drawn for that alone,
    /// and SwiftUI has to ask `==` once it compares rows that way.
    struct GatedRow: View, Equatable {
        let writing: LampDevotional
        let pass: Int
        let drawings: Drawings

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.drawings.note("row compared")
            return lhs.writing == rhs.writing
        }

        var body: some View {
            let _ = drawings.note("row \(writing.id) \(writing.content)")
            Text(writing.title)
        }
    }

    /// The gate as SwiftUI is given it, compared by the gate's own `==`, with
    /// each comparison noted.
    struct NotedGate<Content: View>: View, Equatable {
        let gate: OutOfSightUpdates<Content>
        let drawings: Drawings

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.drawings.note("gate compared")
            return lhs.gate == rhs.gate
        }

        var body: some View { gate }
    }

    /// The writing window's list as it is built: the writings read outside
    /// the gate and handed in, no updates while hidden, and a row compared
    /// by its writing. The gate's content notes each drawing of it, so a
    /// test can tell when the gate has taken a hide or a show; `pass` draws
    /// the list again with nothing changed. Beside it, a reading that says
    /// when a save has reached the views.
    struct GatedList: View {
        let shown: Box
        let pass: Box
        let drawings: Drawings
        @EnvironmentObject private var model: LibraryModel

        var body: some View {
            let all = model.devotionals
            let isShown = shown.value != 0
            let pass = pass.value
            VStack {
                NotedGate(gate: OutOfSightUpdates(isShown: isShown) {
                    let _ = drawings.note(isShown ? "list shown" : "list hidden")
                    ForEach(all) { GatedRow(writing: $0, pass: pass, drawings: drawings).equatable() }
                }, drawings: drawings)
                .equatable()
                OwnObservationScope {
                    let _ = drawings.note("seen \(model.devotionals.map(\.content).joined(separator: " "))")
                    Color.clear
                }
            }
        }
    }

    /// A save draws only the saved writing's row; while the list is hidden
    /// it draws none, and the list is up to date once shown again. Hidden,
    /// the writing window's list drew every row on every save.
    ///
    /// SwiftUI compares a view by its `==` only once it has worked out how
    /// to compare the view's type, which it does away from the main thread
    /// after it first meets the type. Until then it compares the bytes, and
    /// a gate holding a new closure differs, so a hidden gate drew its
    /// content: on a busy machine for long enough to fail a full run. So
    /// the list is drawn again with nothing changed until SwiftUI has asked
    /// both the gate and a row, and only what follows is counted.
    ///
    /// Each step after that waits until the views have taken the one before
    /// it. The hide reaches the gate before the save starts, or the two can
    /// arrive in one update, where the gate draws its content as it is told
    /// to hide, with the saved list. The waits ask for at least one drawing
    /// and the counts are checked after, so a drawing too many fails the
    /// test rather than holding it up until the time limit.
    @Test func aSaveDrawsOnlyItsRowAndNoneWhileTheListIsHidden() async throws {
        let (model, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.savePersonalDevotional(writing("a", "Altar", "A1"))
        _ = try await model.savePersonalDevotional(writing("b", "Bread", "B1"))
        let drawings = Drawings()
        let shown = Box()
        shown.value = 1
        let pass = Box()
        let window = window(
            showing: GatedList(shown: shown, pass: pass, drawings: drawings).environmentObject(model)
        )
        defer { window.close() }
        try await waitUntil(window) { drawings.of("row a A1") >= 1 && drawings.of("row b B1") >= 1 }
        try await waitUntil(window) {
            if drawings.of("gate compared") > 0 && drawings.of("row compared") > 0 { return true }
            pass.value += 1
            return false
        }
        drawings.counts = [:]

        _ = try await model.savePersonalDevotional(writing("b", "Bread", "B2"))
        try await waitUntil(window) { drawings.of("row b B2") >= 1 }
        #expect(drawings.of("row b B2") == 1, "the saved row was drawn \(drawings.of("row b B2")) times")
        #expect(drawings.of("row a A1") == 0, "the row of a writing not saved was drawn again")

        shown.value = 0
        try await waitUntil(window) { drawings.of("list hidden") >= 1 }
        _ = try await model.savePersonalDevotional(writing("a", "Altar", "A2"))
        try await waitUntil(window) { drawings.of("seen A2 B2") >= 1 }
        #expect(drawings.of("row a A2") == 0, "a hidden list drew the saved row")
        #expect(drawings.of("list hidden") == 1, "a hidden list was drawn again for a save")

        shown.value = 1
        try await waitUntil(window) { drawings.of("row a A2") >= 1 }
        #expect(drawings.of("row a A2") == 1, "the saved row was drawn \(drawings.of("row a A2")) times")
        #expect(drawings.of("row b B2") == 1, "showing the list drew a row that had not changed")
    }

    /// The writing window's list is the one above: the writings read outside
    /// its gate and handed in, its rows each a view compared by what they
    /// show, its chips given their counts, its dates in the window's locale.
    /// Read, as hosting it brings up the whole window.
    @Test func theWritingWindowsListIsGatedAndDrawnByTheRow() throws {
        let source = try source("DevotionalEditorView.swift")
        let list = try declaration(of: "WritingEditorLibrary:", in: source)
        #expect(list.contains("let all = model.devotionals\n        OutOfSightUpdates(isShown: isShown) { library(all) }\n            .equatable()"))
        let gated = String(list[try #require(list.range(of: "private func library(_ all")).lowerBound...])
        #expect(!gated.contains("model.devotionals"), "the gated list reads the writings itself")
        #expect(gated.contains("WritingEditorLibraryRow(") && gated.contains("                            .equatable()"))
        #expect(gated.contains("ForEach(chips) { chip($0.title, count: $0.count, category: $0.kind) }"))
        #expect(try declaration(of: "WritingEditorWindow", in: source).contains("isShown: showsLibrary"))
        let row = try declaration(of: "WritingEditorLibraryRow: View, Equatable", in: source)
        #expect(row.contains("let writing: LampDevotional") && row.contains("@Environment(\\.locale) private var locale"))
        #expect(row.contains("locale: locale)"))
    }

    @Test func writingSavesUseTheLoadedModuleAndReadOneRow() throws {
        let source = try source("DevotionalEditorView.swift")
        let editor = try declaration(of: "DevotionalEditorView:", in: source)
        #expect(editor.contains("request.draftDestination(in: model.editableWritingModules)"))
        #expect(editor.contains("moduleID = devotional.moduleID"))
        #expect(editor.components(separatedBy: "moduleID: moduleID,\n                moduleName: moduleName,").count == 3)
        #expect(editor.contains("WritingModuleLine(name: moduleName)"))
        let model = try self.source("LibraryModel.swift")
        let start = try #require(model.range(of: "private func absorbDevotional("))
        let end = try #require(model.range(of: "private func publishDevotionals("))
        let splice = model[start.upperBound..<end.lowerBound]
        #expect(splice.components(separatedBy: "library.").count == 2)
        #expect(splice.contains("library.heldWriting(id: id)"))
        #expect(!splice.contains("readWritings()"))
    }

    /// The editor and the main window's root read the writings only inside
    /// a view of their own, so a save draws that and not them.
    @Test func theEditorAndTheRootReadTheWritingsInAViewOfTheirOwn() throws {
        let editor = try source("DevotionalEditorView.swift")
        let field = try #require(editor.range(of: "held: model.devotionals.map(\\.category)"))
        #expect(editor[..<field.lowerBound].suffix(260).contains("OwnObservationScope {\n"))
        let root = try source("LibraryRootView.swift")
        let palette = try #require(root.range(of: "namedItems: paletteNamedItems(decks: paletteDecks)"))
        #expect(root[..<palette.lowerBound].suffix(200).contains("OwnObservationScope {\n"))
    }

    // MARK: - The writing's text, held apart from the editor

    /// Built as the editor is: it reads `hostRevision` in its body, makes
    /// the page's binding there, and hands the text to views that read it,
    /// each in a scope of its own.
    struct ProseHost: View {
        let prose: WritingProse
        let drawings: Drawings

        var body: some View {
            let _ = prose.hostRevision
            let _ = prose.pageBinding { true }
            let _ = drawings.note("host")
            VStack {
                OwnObservationScope {
                    let _ = drawings.note("reader \(prose.text)")
                    Text(prose.text)
                }
                OwnObservationScope {
                    let _ = drawings.note("filled \(prose.hasContent)")
                    Text(prose.hasContent ? "Save" : "Empty")
                }
            }
        }
    }

    /// The page's report of the typing draws what reads the text, and not
    /// the editor that holds it, though the editor makes the page's binding
    /// as it draws: the page has the text already. Text from anything else
    /// draws the editor, which is how it reaches the page and the Markdown
    /// view, and so does a report from a page out of sight, which the
    /// Markdown view shown in its place has not got. Whether the text holds
    /// anything is told only when that changes, so what reads it is not
    /// drawn for each report.
    @Test func aPageReportDrawsWhatReadsTheTextAndNotTheEditor() async throws {
        let drawings = Drawings()
        let prose = WritingProse()
        let window = window(showing: ProseHost(prose: prose, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reader ") >= 1 && drawings.of("filled false") >= 1 }
        let hosts = drawings.of("host")
        var shown = true
        let page = prose.pageBinding { shown }
        page.wrappedValue = "In the beginning"
        try await waitUntil(window) { drawings.of("reader In the beginning") == 1 }
        page.wrappedValue = "In the beginning was the Word"
        try await waitUntil(window) { drawings.of("reader In the beginning was the Word") == 1 }
        #expect(drawings.of("host") == hosts, "a report drew the editor \(drawings.of("host") - hosts) times")
        #expect(drawings.of("filled true") == 1, "what reads whether there is text was drawn \(drawings.of("filled true")) times")
        prose.hostBinding.wrappedValue = "Restored"
        try await waitUntil(window) { drawings.of("reader Restored") >= 1 }
        let afterHost = drawings.of("host")
        #expect(afterHost > hosts, "text from the host did not draw the editor")
        shown = false
        page.wrappedValue = "Restored, then typed"
        try await waitUntil(window) { drawings.of("reader Restored, then typed") >= 1 }
        #expect(drawings.of("host") > afterHost, "a report from a page out of sight did not draw the editor")
    }

    /// Text that differs from what is held only in how its characters are
    /// composed is taken, as the editor's state took it: equal by `==`, it
    /// would otherwise be dropped, and the restores compare by units.
    @Test func textComposedAnotherWayIsTaken() {
        let prose = WritingProse()
        prose.takeFromPage("Caf\u{E9}")
        prose.takeFromPage("Cafe\u{301}")
        #expect(Array(prose.text.utf8) == Array("Cafe\u{301}".utf8))
        #expect(Array(prose.pageBinding { true }.wrappedValue.utf8) == Array("Cafe\u{301}".utf8))
        prose.set("Caf\u{E9}")
        #expect(Array(prose.text.utf8) == Array("Caf\u{E9}".utf8))
    }

    /// A page and a Markdown view made before a save was recovered as a copy
    /// hold the old prose until they are drawn again. What they report by
    /// then is the copy's, with the copy's links, through a second recovery
    /// too, and what reads the old writing keeps its text.
    @Test func aSurfaceOfARecoveredWritingWritesToTheCopy() {
        let old = WritingProse()
        old.set("Grace (old)")
        let page = old.pageBinding { true }, markdown = old.markdownBinding { true }
        let caret = old.markdownSelectionBinding { true }
        let copy = old.forRecoveredCopy(updatingLinks: { $0.replacingOccurrences(of: "old", with: "copy") })
        copy.set("Grace (copy)")
        #expect(page.wrappedValue == "Grace (copy)")
        let drawn = copy.hostRevision
        page.wrappedValue = "Grace (old) alone"
        #expect(copy.text == "Grace (copy) alone")
        // The surface has not got the copy's links: the editor hands them on.
        #expect(copy.hostRevision > drawn)
        let next = copy.forRecoveredCopy(updatingLinks: { $0.replacingOccurrences(of: "copy", with: "next") })
        markdown.wrappedValue = "By grace (old) alone"
        caret.wrappedValue = NSRange(location: 3, length: 0)
        #expect(next.text == "By grace (next) alone")
        #expect(caret.wrappedValue == NSRange(location: 3, length: 0))
        #expect(next.currentSelection == NSRange(location: 3, length: 0))
        #expect(old.currentText == "Grace (old)")
        #expect(copy.currentText == "Grace (copy) alone")
    }

    // MARK: - The Markdown view and the page out of sight

    /// The Markdown view's typing goes in as the page's does: without
    /// drawing the editor while the view is shown, which holds the text
    /// already, and drawing it once the view is not, for a write that lands
    /// after a switch to the page, which has not got it. Its selection moves
    /// with every key and is taken the same way; set by anything else, it
    /// draws the editor, which hands it to the view.
    @Test func theMarkdownViewsTypingDrawsWhatReadsTheTextAndNotTheEditor() async throws {
        let drawings = Drawings()
        let prose = WritingProse()
        let window = window(showing: ProseHost(prose: prose, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reader ") >= 1 }
        let hosts = drawings.of("host")
        var shown = true
        let text = prose.markdownBinding { shown }
        let selection = prose.markdownSelectionBinding { shown }
        text.wrappedValue = "In"
        selection.wrappedValue = NSRange(location: 2, length: 0)
        try await waitUntil(window) { drawings.of("reader In") == 1 }
        text.wrappedValue = "In the"
        selection.wrappedValue = NSRange(location: 6, length: 0)
        try await waitUntil(window) { drawings.of("reader In the") == 1 }
        #expect(drawings.of("host") == hosts, "a key in the Markdown view drew the editor \(drawings.of("host") - hosts) times")
        #expect(prose.currentSelection == NSRange(location: 6, length: 0))
        #expect(prose.selection == NSRange(location: 6, length: 0))
        shown = false
        text.wrappedValue = "In the beginning"
        try await waitUntil(window) { drawings.of("reader In the beginning") == 1 }
        #expect(drawings.of("host") > hosts, "a write from a Markdown view out of sight did not draw the editor")
        let afterLate = drawings.of("host")
        prose.hostSelectionBinding.wrappedValue = NSRange(location: 0, length: 2)
        #expect(prose.currentSelection == NSRange(location: 0, length: 2))
        try await waitUntil(window) { drawings.of("host") > afterLate }
    }

    struct MarkdownHost: View {
        let prose: WritingProse

        var body: some View {
            let _ = prose.hostRevision
            OwnObservationScope {
                MarkdownTextEditor(
                    text: prose.markdownBinding { true },
                    selection: prose.markdownSelectionBinding { true }
                )
            }
        }
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    /// The Markdown view hands on its text as a native string. Bridged from
    /// the text view, every comparison of it read the view's storage a
    /// character at a time, and the views and tasks that follow the text
    /// compare it many times a key: most of 20 ms a key on a long writing.
    /// What it hands on is the text typed, and its caret.
    @Test func theMarkdownViewHandsOnItsTextNative() async throws {
        let prose = WritingProse()
        prose.set(String(repeating: "In the beginning was the Word. ", count: 40))
        let window = window(showing: MarkdownHost(prose: prose))
        defer { window.close() }
        try await waitUntil(window) { window.contentView.flatMap { textView(in: $0) }?.string.isEmpty == false }
        let view = try #require(window.contentView.flatMap { textView(in: $0) })
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        try await waitUntil(window) { prose.currentText.hasPrefix("In thxe") }
        #expect(prose.currentText.isContiguousUTF8, "the text was handed on bridged")
        #expect(prose.currentText == view.string)
        try await waitUntil(window) { prose.currentSelection == NSRange(location: 6, length: 0) }
    }

    @MainActor @Observable
    final class Surface {
        var pageIsShown = true
    }

    /// Built as the editor's page is: the page made in `WritingPageHost`,
    /// which follows the text only while the page is out of sight.
    struct PageHostHost: View {
        let prose: WritingProse
        let surface: Surface
        let drawings: Drawings

        var body: some View {
            let _ = prose.hostRevision
            let _ = drawings.note("host")
            VStack {
                // The page's binding made as the page is, as the editor's is:
                // one made by the host holds the text as it was then.
                WritingPageHost(isShown: surface.pageIsShown, follow: { _ = prose.text }) {
                    let page = prose.pageBinding { true }
                    let _ = drawings.note("page \(page.wrappedValue)")
                    Text("")
                }
                OwnObservationScope {
                    let _ = drawings.note("reader \(prose.text)")
                    Text(prose.text)
                }
            }
        }
    }

    /// The page kept out of sight behind the Markdown view is given each
    /// edit made there, though the edit does not draw the editor: a report
    /// it sends late, typed before the switch, is then not taken over the
    /// newer text, and it holds the text when it is shown again. Shown, its
    /// own reports do not draw it.
    @Test func thePageOutOfSightIsGivenTheMarkdownViewsTyping() async throws {
        let drawings = Drawings()
        let prose = WritingProse()
        let surface = Surface()
        let window = window(showing: PageHostHost(prose: prose, surface: surface, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reader ") >= 1 && drawings.of("page ") >= 1 }
        prose.pageBinding { true }.wrappedValue = "Typed on the page"
        try await waitUntil(window) { drawings.of("reader Typed on the page") == 1 }
        #expect(drawings.of("page Typed on the page") == 0, "the page shown was drawn for its own report")
        surface.pageIsShown = false
        try await waitUntil(window) { drawings.of("page Typed on the page") == 1 }
        let hosts = drawings.of("host")
        prose.markdownBinding { true }.wrappedValue = "Typed in Markdown"
        try await waitUntil(window) { drawings.of("reader Typed in Markdown") == 1 }
        #expect(drawings.of("page Typed in Markdown") == 1, "the page out of sight was not given the Markdown view's typing")
        #expect(drawings.of("host") == hosts, "the Markdown view's typing drew the editor")
    }

    // MARK: - The documents beside the writing

    private func document(_ name: String, _ text: String) -> DevotionalWorkspaceEditorDocument {
        DevotionalWorkspaceEditorDocument(
            url: URL(fileURLWithPath: "/nonexistent/\(name)"), text: text, persistedText: text
        )
    }

    /// Built as the editor is: it reads `hostRevision` in its body, makes a
    /// surface's binding there, and the views that follow the document read
    /// it themselves, each in a scope of its own.
    struct WorkspaceHost: View {
        let workspace: WritingWorkspaceDocuments
        let drawings: Drawings

        var body: some View {
            let _ = workspace.hostRevision
            let _ = workspace.surfaceTextBinding("Sources.md") { true }
            let _ = drawings.note("host")
            VStack {
                OwnObservationScope {
                    let text = workspace.documents.first?.text ?? ""
                    let _ = drawings.note("reader \(text)")
                    let _ = drawings.note("caret \(workspace.documents.first?.selection.location ?? -1)")
                    Text(text)
                }
                OwnObservationScope {
                    let _ = drawings.note("unsaved \(workspace.dirty.contains("Sources.md"))")
                    Text("")
                }
            }
        }
    }

    @MainActor @Observable
    final class Marks {
        var ranges: [NSRange] = []
        var edits: WritingTextEdits?
    }

    /// The Markdown view drawn in a scope of its own with the marks over
    /// it, as the editor's is.
    struct MarkedMarkdownHost: View {
        let prose: WritingProse
        let marks: Marks
        var drawings = Drawings()

        var body: some View {
            let _ = prose.hostRevision
            OwnObservationScope {
                let _ = drawings.note("marks \(marks.ranges.count)")
                MarkdownTextEditor(
                    text: prose.markdownBinding { true },
                    selection: prose.markdownSelectionBinding { true },
                    reviewRanges: marks.ranges,
                    pendingEdits: marks.edits
                )
            }
        }
    }

    /// A key, and the Markdown view drawn again before the next turn, by
    /// the marks over it changing: the key stays, in the view and in what
    /// a save reads, and the next key adds to it. Handed on a turn later,
    /// the drawing put the text from before the key back in the view while
    /// the key went quietly into the store after it, and the next key
    /// reported text without it, which the save took.
    @Test func aDrawingRightAfterAKeyKeepsTheKey() async throws {
        let prose = WritingProse()
        prose.set("In the beginning was the Word.")
        let marks = Marks()
        let drawings = Drawings()
        let window = window(showing: MarkedMarkdownHost(prose: prose, marks: marks, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { window.contentView.flatMap { textView(in: $0) }?.string == "In the beginning was the Word." }
        let view = try #require(window.contentView.flatMap { textView(in: $0) })
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        marks.ranges = [NSRange(location: 0, length: 2)]
        window.contentView?.layoutSubtreeIfNeeded()
        // The view drawn again with the marks, and the key handed on.
        try await waitUntil(window) { drawings.of("marks 1") >= 1 && prose.currentText.contains("x") }
        #expect(view.string == "In thxe beginning was the Word.", "the drawing put back the text from before the key")
        view.insertText("y", replacementRange: view.selectedRange())
        try await waitUntil(window) { prose.currentText.contains("y") }
        #expect(prose.currentText == view.string)
        #expect(prose.currentText.contains("x"), "the next key reported text without the first")
    }

    /// The host's edits, a restore of wording, made in the Markdown view
    /// in an update and reported after it; a key typed before that report:
    /// the key's report, which has the edits in it, is the one kept. The
    /// older report, taken after it, put the text back as it was before the
    /// key, and a save took that.
    @Test func aKeyAfterTheHostsEditsOutlastsTheirReport() async throws {
        let prose = WritingProse()
        let before = "In the beginning was the Word."
        prose.set(before)
        let marks = Marks()
        let drawings = Drawings()
        let window = window(showing: MarkedMarkdownHost(prose: prose, marks: marks, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { window.contentView.flatMap { textView(in: $0) }?.string == before }
        let view = try #require(window.contentView.flatMap { textView(in: $0) })
        let restored = "In the beginning was the Logos."
        marks.edits = WritingTextEdits(
            token: 1, actionName: "Restore Original Wording",
            edits: [WritingTextEdit(range: (before as NSString).range(of: "Word"), replacement: "Logos")],
            expected: before, result: restored
        )
        window.contentView?.layoutSubtreeIfNeeded()
        // Made in the view, and the key typed before their report's turn.
        #expect(view.string == restored)
        view.setSelectedRange(NSRange(location: (restored as NSString).length, length: 0))
        view.insertText("!", replacementRange: view.selectedRange())
        try await waitUntil(window) { prose.currentText.hasSuffix("!") }
        // A few turns of the main actor, for the edits' report queued
        // before the key: there is nothing it signals when dropped.
        for _ in 0..<5 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prose.currentText == restored + "!", "the edits' report, taken after the key's, dropped the key")
        #expect(view.string == restored + "!")
    }

    @MainActor @Observable
    final class Tab {
        var selected = "A.md"
    }

    /// One Markdown view handed whichever document is selected, as the
    /// editor's is.
    struct TabsHost: View {
        let workspace: WritingWorkspaceDocuments
        let tab: Tab

        var body: some View {
            let _ = workspace.hostRevision
            let id = tab.selected
            MarkdownTextEditor(
                text: workspace.surfaceTextBinding(id) { tab.selected == id },
                selection: workspace.surfaceSelectionBinding(id) { tab.selected == id }
            )
        }
    }

    /// The Markdown view hands its typing on a turn after the key. A key in
    /// one document, and the view handed another before that turn: the
    /// text goes to the document it was typed in, and the one now shown,
    /// saved from what the store holds, keeps its own. Written through the
    /// binding the view held by then, the first document's text went
    /// quietly into the second's, which the view went on showing
    /// unchanged, so its save wrote the first's text over it.
    @Test func typingHandedOnAfterTheTabChangedStaysInItsDocument() async throws {
        let workspace = WritingWorkspaceDocuments()
        workspace.set([document("A.md", "Alpha"), document("B.md", "Beta")])
        let tab = Tab()
        let window = window(showing: TabsHost(workspace: workspace, tab: tab))
        defer { window.close() }
        try await waitUntil(window) { window.contentView.flatMap { textView(in: $0) }?.string == "Alpha" }
        let view = try #require(window.contentView.flatMap { textView(in: $0) })
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText("x", replacementRange: view.selectedRange())
        tab.selected = "B.md"
        window.contentView?.layoutSubtreeIfNeeded()
        func text(_ id: String) -> String? { workspace.all.first { $0.id == id }?.text }
        // The key has reached one document or the other.
        try await waitUntil(window) { text("A.md") == "Alphax" || text("B.md") != "Beta" }
        #expect(text("A.md") == "Alphax")
        #expect(text("B.md") == "Beta")
        #expect(workspace.dirty == ["A.md"])
        guard text("B.md") == "Beta" else { return }
        try await waitUntil(window) { view.string == "Beta" }
    }

    /// A document's surfaces, its page and its Markdown view, report its
    /// typing as the writing's do: what follows the document's text is
    /// drawn, and the editor is not, while the surface is shown; its
    /// unsaved mark is told only as it comes and goes; and what a save
    /// reads has the typing. A save draws the mark, not the editor. A
    /// surface out of sight, and anything else that sets the documents,
    /// draws the editor, which hands them on.
    @Test func aDocumentsSurfaceDrawsWhatReadsItsTextAndNotTheEditor() async throws {
        let drawings = Drawings()
        let workspace = WritingWorkspaceDocuments()
        workspace.set([document("Sources.md", "Saved")])
        let window = window(showing: WorkspaceHost(workspace: workspace, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reader Saved") >= 1 && drawings.of("unsaved false") >= 1 }
        let hosts = drawings.of("host")
        var shown = true
        let text = workspace.surfaceTextBinding("Sources.md") { shown }
        let caret = workspace.surfaceSelectionBinding("Sources.md") { shown }
        text.wrappedValue = "Saved, then"
        try await waitUntil(window) { drawings.of("reader Saved, then") == 1 }
        text.wrappedValue = "Saved, then typed"
        caret.wrappedValue = NSRange(location: 17, length: 0)
        try await waitUntil(window) { drawings.of("caret 17") == 1 }
        #expect(drawings.of("host") == hosts, "a report drew the editor \(drawings.of("host") - hosts) times")
        #expect(drawings.of("unsaved true") == 1, "the unsaved mark was drawn \(drawings.of("unsaved true")) times")
        #expect(workspace.all.first?.text == "Saved, then typed", "what a save reads has not got the typing")
        #expect(workspace.all.first?.selection == NSRange(location: 17, length: 0))
        shown = false
        text.wrappedValue = "Late"
        try await waitUntil(window) { drawings.of("reader Late") >= 1 }
        #expect(drawings.of("host") > hosts, "a report from a surface out of sight did not draw the editor")
        let afterLate = drawings.of("host")
        caret.wrappedValue = NSRange(location: 1, length: 0)
        try await waitUntil(window) { drawings.of("caret 1") >= 1 }
        #expect(drawings.of("host") > afterLate, "a caret set out of sight did not draw the editor")
        let beforeSave = drawings.of("host")
        workspace.takeSaved("Late", in: "Sources.md")
        try await waitUntil(window) { drawings.of("unsaved false") >= 2 }
        #expect(drawings.of("host") == beforeSave, "a save drew the editor")
        #expect(workspace.all.first?.isDirty == false)
        var moved = workspace.all
        moved[0].text = "Moved on disk"
        moved[0].persistedText = "Moved on disk"
        workspace.set(moved)
        try await waitUntil(window) { drawings.of("reader Moved on disk") >= 1 }
        #expect(drawings.of("host") > beforeSave, "a change from the disk did not draw the editor")
        let revision = workspace.hostRevision
        workspace.set(workspace.all)
        #expect(workspace.hostRevision == revision, "the same documents drew the editor")
    }

    /// A save that settles a conflict or an error draws the editor, which
    /// shows them; the document is saved either way.
    @Test func aSaveThatSettlesAConflictDrawsTheEditor() {
        let workspace = WritingWorkspaceDocuments()
        var conflicted = document("Sources.md", "Mine")
        conflicted.externalText = "Theirs"
        workspace.set([conflicted])
        let revision = workspace.hostRevision
        workspace.takeSaved("Mine", in: "Sources.md")
        #expect(workspace.all[0].externalText == nil)
        #expect(workspace.all[0].persistedText == "Mine")
        #expect(workspace.hostRevision > revision, "a conflict settled by a save left the editor showing it")
    }

    /// A surface's edit clears its document's error, as any edit does, and
    /// draws the editor to take the error away.
    @Test func aDocumentsSurfaceClearsItsErrorAndDrawsTheEditorToSaySo() {
        let workspace = WritingWorkspaceDocuments()
        var failed = document("Sources.md", "Saved")
        failed.errorMessage = "The disk is full."
        workspace.set([failed])
        let revision = workspace.hostRevision
        workspace.surfaceTextBinding("Sources.md") { true }.wrappedValue = "Saved again"
        #expect(workspace.all[0].errorMessage == nil)
        #expect(workspace.all[0].text == "Saved again")
        #expect(workspace.hostRevision > revision)
    }

    /// A document's text that differs only in how its characters are
    /// composed is taken, from a surface and from the host, as the editor's
    /// state took it.
    @Test func aDocumentsTextComposedAnotherWayIsTaken() {
        let workspace = WritingWorkspaceDocuments()
        workspace.set([document("Sources.md", "Caf\u{E9}")])
        let revision = workspace.hostRevision
        workspace.set([document("Sources.md", "Cafe\u{301}")])
        #expect(Array(workspace.all[0].text.utf8) == Array("Cafe\u{301}".utf8))
        #expect(workspace.hostRevision > revision)
        workspace.surfaceTextBinding("Sources.md") { true }.wrappedValue = "Caf\u{E9}"
        #expect(Array(workspace.all[0].text.utf8) == Array("Caf\u{E9}".utf8))
        #expect(Array(workspace.documents[0].text.utf8) == Array("Caf\u{E9}".utf8))
    }

    // MARK: - What the assistant is told

    struct FocusHost: View {
        let prose: WritingProse
        let feed: WritingFocusFeed
        let drawings: Drawings

        var body: some View {
            let _ = drawings.note("host")
            VStack {
                WritingFocusFollower(focus: {
                    .markdown(documentPath: "draft.md", documentName: "Main Prose", text: prose.text, selection: prose.selection)
                }, feed: feed)
                OwnObservationScope {
                    let _ = drawings.note("pane \(feed.focus.selectedText ?? "")")
                    Text("")
                }
                OwnObservationScope {
                    let _ = drawings.note("reader \(prose.text)")
                    Text("")
                }
            }
        }
    }

    /// The assistant's pane is told what is open and selected only when
    /// that changes: a key in the Markdown view moves the caret and changes
    /// the text, and neither draws the pane.
    @Test func theAssistantIsToldTheFocusOnlyWhenItChanges() async throws {
        let drawings = Drawings()
        let prose = WritingProse()
        let feed = WritingFocusFeed()
        feed.focus = .markdown(documentPath: "draft.md", documentName: "Main Prose", text: "", selection: NSRange())
        let window = window(showing: FocusHost(prose: prose, feed: feed, drawings: drawings))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("reader ") >= 1 && drawings.of("pane ") >= 1 }
        let panes = drawings.of("pane ")
        let text = prose.markdownBinding { true }
        let selection = prose.markdownSelectionBinding { true }
        text.wrappedValue = "In the beginning"
        selection.wrappedValue = NSRange(location: 16, length: 0)
        try await waitUntil(window) { drawings.of("reader In the beginning") == 1 }
        text.wrappedValue = "In the beginning was"
        selection.wrappedValue = NSRange(location: 20, length: 0)
        try await waitUntil(window) { drawings.of("reader In the beginning was") == 1 }
        #expect(drawings.of("pane ") == panes, "a key drew the pane \(drawings.of("pane ") - panes) times")
        selection.wrappedValue = NSRange(location: 0, length: 2)
        try await waitUntil(window) { drawings.of("pane In") == 1 }
    }

    /// The visual editor's selection is kept with the document it was read
    /// in, and asked for by the document shown: a message sent as the
    /// writer moves from one document to another is sent with the path and
    /// the words of one document, never the words of the last with the path
    /// of the next.
    @Test func aVisualSelectionGoesOnlyWithItsOwnDocument() {
        let feed = WritingFocusFeed()
        feed.setVisualSelection("the Word", in: "A.md")
        #expect(feed.visualSelectedText(in: "A.md") == "the Word")
        #expect(feed.visualSelectedText(in: "B.md") == nil)
        #expect(feed.visualSelectedText(in: nil) == nil, "the writing itself was given a document's words")
        feed.setVisualSelection("light", in: nil)
        #expect(feed.visualSelectedText(in: nil) == "light")
        #expect(feed.visualSelectedText(in: "A.md") == nil)
    }

    /// The editor's own views read none of the text, the writing's or a
    /// document's, and none of the marks drawn over it, so neither a
    /// surface's report nor the marks that follow it draw any of them: the
    /// views that follow the text are handed the `WritingProse` or the
    /// `WritingWorkspaceDocuments` and read them themselves, and what reads
    /// the rest is drawn in a scope of its own, as is the page's follow of
    /// the text while it is out of sight. Read rather than driven, because
    /// hosting the whole editor brings up its page and its workspace.
    /// Comments and strings are left out of the reading.
    @Test func theEditorsViewsReadNoneOfTheText() throws {
        let editor = String(try declaration(of: "DevotionalEditorView", in: try source("DevotionalEditorView.swift")))
        #expect(!editor.contains("@State private var content ="), "the text is the editor's own state again")
        #expect(editor.contains("markdownContent: pageTextBinding,"), "the page is not given the binding that leaves the editor alone")
        #expect(editor.contains("let mode = $editorMode\n        guard let id = selectedWorkspaceDocumentID else {\n            return prose.pageBinding { mode.wrappedValue == .visual }"),
                "a report from a page out of sight would not reach the Markdown view, or the page's binding keeps the editor")
        #expect(editor.contains("OwnObservationScope { agentWorkspacePane }"))
        #expect(editor.contains("        let _ = prose.hostRevision\n"), "text from the host would not reach the page")
        #expect(editor.contains("        let _ = workspace.hostRevision\n"), "a document set by the host would not reach its surfaces")
        #expect(editor.contains("text: markdownTextBinding,"), "the Markdown view is not given the binding that leaves the editor alone")
        #expect(editor.contains("markdownContent: pageTextBinding,"))
        #expect(editor.contains("editorFocus: focusFeed.focus,"), "the assistant's pane works out the focus itself, reading the text")
        #expect(editor.contains("currentFocus: { editorFocus },"), "a message would be sent with the focus the pane was last drawn with")
        #expect(editor.contains("selectedText: focusFeed.visualSelectedText(in: selectedWorkspaceDocumentID)"),
                "the focus pairs the document shown with a selection read in another")
        #expect(editor.contains("focusFeed.setVisualSelection(text, in: document)"))
        #expect(editor.contains("if showingAgentWorkspace {\n                WritingFocusFollower("),
                "the focus is worked out on every key with the assistant closed")
        #expect(editor.contains("guard selection.length > 0 else {\n            return WritingEditorFocus(documentPath: path, documentName: name, isVisual: false)\n        }\n        return .markdown("),
                "the focus reads the whole text with nothing selected")
        let bare = editor
            .replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #""(?:[^"\\\n]|\\.)*""#, with: "\"\"", options: .regularExpression)
        let code = withoutScopes(bare)
        let declarations = try NSRegularExpression(
            pattern: #"^    (?:private |fileprivate )?(?:var (\w+): some View \{|func (\w+)\([^{]*-> some View \{)"#,
            options: [.anchorsMatchLines]
        )
        let reads = try NSRegularExpression(
            pattern: #"(?<![.\w])(content|activeText|editedFields|isDirty|editorFocus)\b(?!\s*\()|\.wrappedValue\b|\.(text|documents|isDirty|ranges|restorable|isUnshown|isPartlyShown|agentNote)\b"#
        )
        let whole = NSRange(code.startIndex..., in: code)
        var checked: [String] = []
        for match in declarations.matches(in: code, range: whole) {
            let nameRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let name = String(code[Range(nameRange, in: code)!])
            // Drawn only in a scope of its own, which is what it reads for.
            guard !bare.contains("OwnObservationScope { \(name) }") else { continue }
            let start = Range(match.range, in: code)!.upperBound
            let end = try #require(code.range(of: "\n    }\n", range: start..<code.endIndex)).lowerBound
            let block = String(code[start..<end])
            checked.append(name)
            for read in reads.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                Issue.record("\(name) reads \(block[Range(read.range, in: block)!]), so the page's report would draw the editor")
            }
        }
        #expect(checked.contains("body") && checked.contains("contentColumn") && checked.contains("visualEditorPane")
                    && checked.contains("markdownEditorPane") && checked.contains("documentTab"),
                "the editor's views were not found: \(checked)")
    }

    /// The review session is observed, not published: a view is drawn for
    /// what it reads of it, so the marks drawn after a pause draw the views
    /// that show them. Published, every change to them drew the editor that
    /// holds it, whatever it read.
    @Test func theReviewSessionIsObservedNotPublished() {
        let session: Any = WritingReviewSession(obligations: { WritingReviewObligations(fileURL: nil) })
        #expect(session is any Observable)
        #expect(!(session is any ObservableObject))
    }

    /// The assistant's pane reads none of the writing's text in its own
    /// views: it is handed the `WritingProse`, and a report of the typing
    /// draws only the views that follow it, the one that hands it to the
    /// workspace and those that say whether the workspace has caught up.
    /// Read rather than driven, as the editor's views are.
    @Test func theAssistantsPaneReadsNoneOfTheText() throws {
        let pane = String(try declaration(
            of: "DevotionalAgentWorkspaceView", in: try source("DevotionalAgentWorkspaceView.swift")
        ))
        #expect(pane.contains("    let draft: WritingProse\n"), "the pane is handed the text again")
        // A queued message goes in the update a reply ends, perhaps the one
        // the writer moved to another document in, which reaches the pane's
        // `editorFocus` an update later.
        #expect(pane.contains("preparePrompt: { [currentFocus, dismissed = $dismissedFocus,"), "a message is sent with the focus the pane was last drawn with")
        #expect(!pane.contains("focus: sentFocus"))
        let code = pane
            .replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #""(?:[^"\\\n]|\\.)*""#, with: "\"\"", options: .regularExpression)
        let declarations = try NSRegularExpression(
            pattern: #"^    (?:private |fileprivate )?(?:var (\w+): some View \{|func (\w+)\([^{]*-> some View \{)"#,
            options: [.anchorsMatchLines]
        )
        let reads = try NSRegularExpression(pattern: #"draft\.text\b|(?<![.\w])workspaceDraft\b|editorWriting\b"#)
        var checked: [String] = []
        for match in declarations.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            let nameRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let name = String(code[Range(nameRange, in: code)!])
            let start = Range(match.range, in: code)!.upperBound
            let end = try #require(code.range(of: "\n    }\n", range: start..<code.endIndex)).lowerBound
            let block = String(code[start..<end])
            checked.append(name)
            for read in reads.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                Issue.record("\(name) reads \(block[Range(read.range, in: block)!]), so a report of the typing would draw the pane")
            }
        }
        #expect(checked.contains("body") && checked.contains("draftSection"), "the pane's views were not found: \(checked)")
    }

    /// `code` without what is read in a scope of its own: the body of each
    /// `OwnObservationScope { … }`, the page's follow of the text while it
    /// is out of sight (`WritingPageHost`), and what the assistant is told
    /// (`WritingFocusFollower`), by brace matching.
    private func withoutScopes(_ code: String) -> String {
        var result = code
        for opening in ["OwnObservationScope {", "follow: {", "focus: {"] {
            while let start = result.range(of: opening) {
                var depth = 0
                var index = result.index(before: start.upperBound)
                repeat {
                    if result[index] == "{" { depth += 1 }
                    if result[index] == "}" { depth -= 1 }
                    index = result.index(after: index)
                } while depth > 0 && index < result.endIndex
                result.replaceSubrange(start.lowerBound..<index, with: "SCOPED")
            }
        }
        return result
    }
}
