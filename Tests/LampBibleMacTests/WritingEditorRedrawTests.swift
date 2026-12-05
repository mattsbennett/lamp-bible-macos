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
        window.orderBack(nil)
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

    private func model() async throws -> (LibraryModel, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-redraw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let defaults = try #require(UserDefaults(suiteName: "lamp.redraw.\(UUID().uuidString)"))
        return (LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil), root)
    }

    /// A view that holds the library without watching it is not drawn when
    /// the library changes, and the value it reads through `LibraryReading`
    /// still follows the library.
    @Test func aLibraryReadingFollowsTheLibraryAndItsHolderIsLeftAlone() async throws {
        let (model, root) = try await model()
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
        let (model, root) = try await model()
        defer { try? FileManager.default.removeItem(at: root) }
        let (other, otherRoot) = try await self.model()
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

    private func source(_ file: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/\(file)")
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
        for state in ["saveState", "savedFields", "statistics", "selectedWordCount"] {
            #expect(!editor.contains("@State private var \(state)"), "\(state) is the editor's own state again")
        }
        #expect(editor.contains("OwnObservationScope { visualFormattingToolbar }"))
    }

    /// Each host makes the editor's Done, a new closure each time, in a view
    /// the library's changes do not draw. Made in a view that watches the
    /// library, it drew the whole editor again on every save of the writing.
    @Test func eachHostMakesDoneWhereTheLibraryDoesNotDrawIt() throws {
        let section = try source("DevotionalsAndQuizzesView.swift")
        let host = try declaration(of: "InPlaceWritingEditor", in: section)
        #expect(host.contains("WritingEditorDone("))
        #expect(!host.contains("@EnvironmentObject") && !host.contains("@ObservedObject"))
        #expect(section.components(separatedBy: "WritingEditorDone(").count == 2, "Done is made outside its host")
        let window = try declaration(of: "WritingEditorWindow", in: try source("DevotionalEditorView.swift"))
        #expect(window.contains("WritingEditorDone("))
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
        let (model, root) = try await model()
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
        let (model, root) = try await model()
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
        let (model, root) = try await model()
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

    /// The editor's own views read none of the writing's text, so the page's
    /// report draws none of them: the views that follow the text are handed
    /// the `WritingProse` and read it themselves, and the assistant's pane,
    /// which is handed the text, is drawn in a scope of its own. Read rather
    /// than driven, because hosting the whole editor brings up its page and
    /// its workspace. Comments and strings are left out of the reading.
    @Test func theEditorsViewsReadNoneOfTheText() throws {
        let editor = String(try declaration(of: "DevotionalEditorView", in: try source("DevotionalEditorView.swift")))
        #expect(!editor.contains("@State private var content ="), "the text is the editor's own state again")
        #expect(editor.contains("markdownContent: pageTextBinding,"), "the page is not given the binding that leaves the editor alone")
        #expect(editor.contains("let mode = $editorMode\n        return prose.pageBinding { mode.wrappedValue == .visual }"),
                "a report from a page out of sight would not reach the Markdown view, or the page's binding keeps the editor")
        #expect(editor.contains("OwnObservationScope { agentWorkspacePane }"))
        #expect(editor.contains("        let _ = prose.hostRevision\n"), "text from the host would not reach the page")
        let code = editor
            .replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #""(?:[^"\\\n]|\\.)*""#, with: "\"\"", options: .regularExpression)
        let declarations = try NSRegularExpression(
            pattern: #"^    (?:private |fileprivate )?(?:var (\w+): some View \{|func (\w+)\([^{]*-> some View \{)"#,
            options: [.anchorsMatchLines]
        )
        let reads = try NSRegularExpression(
            pattern: #"(?<![.\w])(content|activeText|editedFields|isDirty)\b(?!\s*\()|\.wrappedValue\b"#
        )
        let whole = NSRange(code.startIndex..., in: code)
        var checked: [String] = []
        for match in declarations.matches(in: code, range: whole) {
            let nameRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let name = String(code[Range(nameRange, in: code)!])
            guard name != "agentWorkspacePane" else { continue }
            let start = Range(match.range, in: code)!.upperBound
            let end = try #require(code.range(of: "\n    }\n", range: start..<code.endIndex)).lowerBound
            let block = String(code[start..<end])
            checked.append(name)
            for read in reads.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                Issue.record("\(name) reads \(block[Range(read.range, in: block)!]), so the page's report would draw the editor")
            }
        }
        #expect(checked.contains("body") && checked.contains("contentColumn") && checked.contains("visualEditorPane"),
                "the editor's views were not found: \(checked)")
    }
}
