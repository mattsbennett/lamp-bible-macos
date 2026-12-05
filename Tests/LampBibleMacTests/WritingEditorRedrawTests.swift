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
            LibraryWritingsReading(model.writings) {
                let shown = model.devotionals.map { "\($0.title): \($0.content)" }.joined(separator: ", ")
                let _ = drawings.note("writings \(shown)")
                Text(shown)
            }
        }
    }

    /// A save of a writing draws what shows the writings, and nothing that
    /// only watches the library. Every autosave puts the saved copy in the
    /// list, and published by the library itself it drew the main window's
    /// root, its reader and its tab bar, though none of them shows a writing.
    @Test func aSaveDrawsWhatShowsTheWritingsAndNotWhatWatchesTheLibrary() async throws {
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

    struct GatedRow: View, Equatable {
        let writing: LampDevotional
        let drawings: Drawings

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.writing == rhs.writing }

        var body: some View {
            let _ = drawings.note("row \(writing.id) \(writing.content)")
            Text(writing.title)
        }
    }

    /// The writing window's list as it is built: watching the writings,
    /// taking no updates while hidden, and a row compared by its writing.
    /// Beside it, outside the gate, a reading that says when a save has
    /// reached the views.
    struct GatedList: View {
        let shown: Box
        let drawings: Drawings
        @EnvironmentObject private var model: LibraryModel

        var body: some View {
            VStack {
                LibraryWritingsReading(model.writings) {
                    OutOfSightUpdates(isShown: shown.value != 0) {
                        ForEach(model.devotionals) { GatedRow(writing: $0, drawings: drawings).equatable() }
                    }
                    .equatable()
                }
                LibraryWritingsReading(model.writings) {
                    let _ = drawings.note("seen \(model.devotionals.map(\.content).joined(separator: " "))")
                    Color.clear
                }
            }
        }
    }

    /// A save draws only the saved writing's row; while the list is hidden
    /// it draws none, and the list is up to date once shown again. Hidden,
    /// the writing window's list drew every row on every save.
    @Test func aSaveDrawsOnlyItsRowAndNoneWhileTheListIsHidden() async throws {
        let (model, root) = try await model()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.savePersonalDevotional(writing("a", "Altar", "A1"))
        _ = try await model.savePersonalDevotional(writing("b", "Bread", "B1"))
        let drawings = Drawings()
        let shown = Box()
        shown.value = 1
        let window = window(showing: GatedList(shown: shown, drawings: drawings).environmentObject(model))
        defer { window.close() }
        try await waitUntil(window) { drawings.of("row a A1") == 1 && drawings.of("row b B1") == 1 }

        _ = try await model.savePersonalDevotional(writing("b", "Bread", "B2"))
        try await waitUntil(window) { drawings.of("row b B2") == 1 }
        #expect(drawings.of("row a A1") == 1, "the row of a writing not saved was drawn again")

        shown.value = 0
        _ = try await model.savePersonalDevotional(writing("a", "Altar", "A2"))
        try await waitUntil(window) { drawings.of("seen A2 B2") == 1 }
        #expect(drawings.of("row a A2") == 0, "a hidden list drew the saved row")

        shown.value = 1
        try await waitUntil(window) { drawings.of("row a A2") == 1 }
        #expect(drawings.of("row b B2") == 1, "showing the list drew a row that had not changed")
    }

    /// The writing window's list is the one above: watching the writings,
    /// gated on whether it shows, its rows each a view compared by what they
    /// show. Read, as hosting it brings up the whole window.
    @Test func theWritingWindowsListIsGatedAndDrawnByTheRow() throws {
        let source = try source("DevotionalEditorView.swift")
        let list = try declaration(of: "WritingEditorLibrary:", in: source)
        #expect(list.contains("LibraryWritingsReading(model.writings) {\n            OutOfSightUpdates(isShown: isShown) { library }\n                .equatable()"))
        #expect(list.contains("WritingEditorLibraryRow(") && list.contains("                            .equatable()"))
        #expect(try declaration(of: "WritingEditorWindow", in: source).contains("isShown: showsLibrary"))
        #expect(try declaration(of: "WritingEditorLibraryRow: View, Equatable", in: source).contains("let writing: LampDevotional"))
    }

    /// Every view that reads the writings watches them. The library does not
    /// publish them, so a view that read them and watched only the library
    /// would show a list as it was when something else last drew it.
    @Test func everyViewThatReadsTheWritingsWatchesThem() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(files.count > 50)
        let reads = try NSRegularExpression(pattern: #"\b(model|libraryModel)\??\.(devotionals|devotionalsRevision)\b"#)
        let declarations = try NSRegularExpression(
            pattern: #"\n(?:private |fileprivate )?(?:struct|extension) (\w+)[^\n{]*\{"#
        )
        var readers: [String: (reads: Bool, watches: Bool)] = [:]
        var views: Set<String> = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let whole = NSRange(text.startIndex..., in: text)
            for match in declarations.matches(in: text, range: whole) {
                guard let start = Range(match.range, in: text),
                      let name = Range(match.range(at: 1), in: text).map({ String(text[$0]) }) else { continue }
                let end = text.range(of: "\n}\n", range: start.upperBound..<text.endIndex)?.lowerBound ?? text.endIndex
                let block = String(text[start.lowerBound..<end])
                if block.hasPrefix("\nstruct") || block.hasPrefix("\nprivate struct") || block.hasPrefix("\nfileprivate struct"),
                   block.prefix(while: { $0 != "{" }).contains("View") {
                    views.insert(name)
                }
                let found = reads.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)) != nil
                let entry = readers[name] ?? (false, false)
                readers[name] = (entry.reads || found, entry.watches || block.contains("LibraryWritingsReading("))
            }
        }
        let unwatched = readers.filter { views.contains($0.key) && $0.value.reads && !$0.value.watches }.keys.sorted()
        #expect(unwatched.isEmpty, "views that read the writings without watching them: \(unwatched)")
        #expect(readers["DevotionalsView"]?.reads == true && readers["WritingEditorLibrary"]?.reads == true)
    }
}
