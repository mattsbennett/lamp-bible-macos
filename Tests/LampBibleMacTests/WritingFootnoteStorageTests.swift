import AppKit
import Foundation
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A writing kept as blocks has no place for a note written beneath its
/// prose. Every save here has to leave the note in the Footnotes field, and
/// the editor's own text and field as the writer has them.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct WritingFootnoteStorageTests {
    private static let blocks = #"""
        [{"type":"paragraph","content":{"text":"Grace alone."},"future":"first"},\#
        {"type":"paragraph","content":{"text":"Faith alone."},"future":"second"}]
        """#
    private static let prose = "Grace alone.\n\nFaith alone."
    private static let field = "[^1]: Old"
    private static let note = "[^2]: See Ephesians 2"
    private static let page = "Grace alone.\n\nFaith alone.[^2]\n\n" + note
    private static let storedProse = "Grace alone.\n\nFaith alone.[^2]"
    private static let storedField = field + "\n\n" + note

    private func withModel(_ body: (LibraryModel, URL, TemporaryDefaults) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-footnotes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.footnotes.")
        defer { temporary.remove() }
        let model = LibraryModel(
            library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil
        )
        try await body(model, root, temporary)
    }

    private func writing(
        _ id: String, title: String = "Opening", module: String = LampPersonalModule.writing.id,
        json: String = blocks, field: String? = field, saved: Date? = nil
    ) -> LampDevotional {
        LampDevotional(
            id: id, moduleID: module, moduleName: LampPersonalModule.writing.name, title: title,
            content: LampPortableDevotionalContent.plainText(from: json) ?? "",
            contentJSON: json, footnotes: field, lastModified: saved, isEditable: true
        )
    }

    private func body(
        _ markdown: String, field: String = field, over json: String? = blocks, bodyChanged: Bool = true
    ) async throws -> StoredWritingBody {
        try await WritingChatTurns.storedBody(
            markdown: markdown, footnotes: field, originalJSON: json,
            originalPlainContent: json.flatMap(LampPortableDevotionalContent.plainText(from:)) ?? markdown,
            bodyChanged: bodyChanged
        )
    }

    // MARK: - What a save stores

    @Test func aNoteOnThePageIsStoredInTheFieldAndSoIsATitleAfterIt() async throws {
        try await withModel { model, root, _ in
            var held = try await model.savePersonalDevotional(writing(UUID().uuidString))
            // The editor's text and field stay as they are after a save, so
            // the second is of the same body, over what the first stored.
            for title in ["Opening", "Renamed"] {
                let stored = try await WritingChatTurns.storedBody(
                    markdown: Self.page, footnotes: Self.field, originalJSON: held.contentJSON,
                    originalPlainContent: held.content, bodyChanged: title == "Opening"
                )
                let edit = writing(held.id, title: title, json: try #require(stored.contentJSON), field: stored.footnotes)
                #expect(edit.content == stored.plainContent)
                let outcome = try await model.saveHeldWriting(edit, heldAt: held.lastModified, mayPutBack: { true })
                guard case .saved(let saved, _) = outcome else { Issue.record("not saved: \(outcome)"); return }
                let read = try #require(try await model.library.heldWriting(id: held.id))
                #expect(read.title == title)
                #expect(read.footnotes == Self.storedField)
                #expect(read.displayMarkdown == Self.storedProse)
                #expect(read.contentJSON?.contains(#""future":"first""#) == true)
                if title == "Renamed" { #expect(LampExactID.same(read.contentJSON, held.contentJSON)) }
                held = saved
            }
            await model.refreshNow()
            var opened: WritingEditorLoad?
            await WritingEditorLoad.open(id: held.id, in: model, active: { true }, apply: { opened = $0 })
            #expect(opened?.page.markdown == Self.storedProse)
            #expect(opened?.writing.footnotes == Self.storedField)
        }
    }

    /// A save of the title alone writes back the body it was given, marker
    /// or none. The page can show the body otherwise than its blocks spell it.
    @Test func anUnchangedBodyIsNotWrittenAgain() async throws {
        let marked = #"[{"type":"paragraph","content":{"text":"Grace.","footnote_refs":[{"id":"1","offset":6}]}},{"type":"image","mediaId":"sun"}]"#
        let noted = #"[{"type":"heading","level":2,"content":{"text":"Grace"}},{"type":"paragraph","content":{"text":"[^1]: Its own"}}]"#
        let wrapped = #"[{"type":"paragraph","content":{"text":"Grace.[^1]\n\n[^1]: Its own"}}]"#
        for (json, shown) in [
            (marked, "Grace.[^1]\n\n![](lamp-media://w/sun)"), (noted, "## Grace\n\n[^1]: Its own"),
            (wrapped, "Grace.[^1]\n\n[^1]: Its own"), (Self.blocks, Self.prose),
        ] {
            #expect(try await body(shown, over: json, bodyChanged: false) == StoredWritingBody(
                contentJSON: json, plainContent: LampPortableDevotionalContent.plainText(from: json) ?? "",
                footnotes: Self.field
            ))
        }
    }

    /// Blocks brought down to one bare paragraph are stored as Markdown from
    /// the next save on, so a note is not first moved out and then back.
    @Test func everySaveOfOneTextStoresTheSame() async throws {
        let bare = #"[{"type":"paragraph","content":{"text":"Grace alone."}},{"type":"paragraph","content":{"text":"Faith."}}]"#
        for (json, text) in [
            (Self.blocks, Self.page), (Self.blocks, "Grace alone.\n\n[^2]: Loose"), (bare, Self.page),
            (bare, "Grace alone.\n\n[^2]: Loose"), (bare, "Grace alone.\n\n[^1]: Old"),
        ] {
            let first = try await body(text, over: json)
            // The note's words are in one of the two, whichever it is.
            #expect((first.plainContent + first.footnotes).contains(text.suffix(5)))
            for changed in [true, false] {
                let next = try await WritingChatTurns.storedBody(
                    markdown: text, footnotes: Self.field, originalJSON: first.contentJSON,
                    originalPlainContent: first.plainContent, bodyChanged: changed
                )
                #expect(next == first, "\(text)")
            }
        }
        // A writing in Markdown keeps its notes beneath its prose.
        #expect(try await body(Self.page, over: nil)
            == StoredWritingBody(contentJSON: nil, plainContent: Self.page, footnotes: Self.field))
    }

    @Test func aNoteTheAssistantWritesIsStoredInTheField() async throws {
        try await withModel { model, root, _ in
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id))
            let workspace = DevotionalAgentWorkspaceStore.workspaceURL(libraryRootURL: root, devotionalID: id)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try await DevotionalAgentWorkspaceStore.writeDraftContent(Self.prose, to: workspace)
            try await WritingChatTurns.begin(writingID: id, turnID: nil, libraryModel: model)
            try await DevotionalAgentWorkspaceStore.writeDraftContent(Self.page, to: workspace)
            let outcome = try await WritingChatTurns.collect(writingID: id, turnID: UUID(), libraryModel: model)
            #expect(outcome == .take(Self.page))
            let stored = try #require(try await model.library.heldWriting(id: id))
            #expect(stored.footnotes == Self.storedField)
            #expect(stored.displayMarkdown == Self.storedProse)
            // The next turn starts from the stored text, and moves nothing.
            #expect(try await WritingChatTurns.begin(writingID: id, turnID: nil, libraryModel: model) == .unchanged)
            #expect(try await model.library.heldWriting(id: id) == stored)
        }
    }

    // MARK: - A turn no window is watching

    /// One turn's writes to a writing of blocks, taken in as they come.
    @MainActor private struct Turn {
        let id = UUID().uuidString, turn = UUID()
        let model: LibraryModel
        let workspace: URL

        init(_ model: LibraryModel, root: URL, _ writing: (String) -> LampDevotional) async throws {
            self.model = model
            workspace = DevotionalAgentWorkspaceStore.workspaceURL(libraryRootURL: root, devotionalID: id)
            try await model.savePersonalDevotional(writing(id))
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try await DevotionalAgentWorkspaceStore.writeDraftContent(prose, to: workspace)
            try await WritingChatTurns.begin(writingID: id, turnID: nil, libraryModel: model)
        }

        func write(_ draft: String) async throws -> DevotionalAgentDraftReconciler.Outcome {
            try await DevotionalAgentWorkspaceStore.writeDraftContent(draft, to: workspace)
            return try await collect()
        }

        func collect() async throws -> DevotionalAgentDraftReconciler.Outcome {
            try await WritingChatTurns.collect(writingID: id, turnID: turn, libraryModel: model)
        }

        func stored() async throws -> LampDevotional { try #require(try await model.library.heldWriting(id: id)) }

        /// Stored as a pass stores it: to the database, and not the list.
        func bringIn(
            json: String, field: String?, title: String? = nil, later seconds: Double
        ) async throws -> LampDevotional {
            let now = try await stored()
            try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: now.moduleID, moduleName: now.moduleName, title: title ?? now.title,
                content: LampPortableDevotionalContent.plainText(from: json) ?? "", contentJSON: json, footnotes: field,
                lastModified: try #require(now.lastModified).addingTimeInterval(seconds), isEditable: true
            ), preserveLastModified: true)
            return try await stored()
        }
    }

    /// The first write's note moves to the field, and the writing no longer
    /// reads as the draft does. Nobody edited it.
    @Test func everyWriteOfOneTurnIsTakenThoughANoteMoved() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            #expect(try await turn.write(Self.page) == .take(Self.page))
            #expect(try await turn.stored().footnotes == Self.storedField)
            // A look with nothing new written.
            #expect(try await turn.collect() == .unchanged)

            let more = "Grace alone, always." + Self.page.dropFirst("Grace alone.".count)
            #expect(try await turn.write(more) == .take(more))
            #expect(try await turn.stored().displayMarkdown == "Grace alone, always.\n\nFaith alone.[^2]")
            #expect(try await turn.stored().footnotes == Self.storedField, "stored once")

            // In the place of its first wording. The library trims the
            // field, so the last space is not stored.
            for reworded in [more + ":8 ", more + ":9"] {
                #expect(try await turn.write(reworded) == .take(reworded))
                #expect(try await turn.stored().displayMarkdown == "Grace alone, always.\n\nFaith alone.[^2]")
                #expect(try await turn.stored().footnotes == Self.storedField + reworded.suffix(reworded.count - more.count)
                    .trimmingCharacters(in: .whitespaces))
            }

            // A label the writer's own note has: renumbered, once.
            let clash = "Grace alone.[^1]\n\nFaith alone.\n\n[^1]: Another"
            for draft in [clash, clash + ", and more"] {
                #expect(try await turn.write(draft) == .take(draft))
                #expect(try await turn.stored().displayMarkdown == "Grace alone.[^2]\n\nFaith alone.")
                #expect(try await turn.stored().footnotes
                    == Self.field + "\n\n[^2]: Another" + draft.dropFirst(clash.count))
            }
        }
    }

    /// Taken out in two writes, either half first. After the first, the draft
    /// reads just as the stored writing does.
    @Test(arguments: [storedProse, prose + "\n\n" + note])
    func aNoteTheAssistantTakesOutAgainLeavesTheField(halfway: String) async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            for draft in [Self.page, halfway, Self.prose] {
                #expect(try await turn.write(draft) == .take(draft))
            }
            #expect(try await turn.stored().displayMarkdown == Self.prose)
            #expect(try await turn.stored().footnotes == Self.field)
        }
    }

    /// What a run left after its window closed is taken in as the next turn
    /// begins, and that turn's own writes follow it.
    @Test func aWriteAfterOneTakenInAtTheStartIsTaken() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            try await DevotionalAgentWorkspaceStore.writeDraftContent(Self.page, to: turn.workspace)
            #expect(try await WritingChatTurns.begin(writingID: turn.id, turnID: nil, libraryModel: model) == .take(Self.page))
            let next = Self.page + ":8"
            #expect(try await turn.write(next) == .take(next))
            #expect(try await turn.stored().footnotes == Self.storedField + ":8")
        }
    }

    /// A workspace made from the list's copy, over an edit a pass has stored
    /// and the list does not show yet: nobody wrote that draft.
    @Test func aNewWorkspacesDraftIsNotSavedOverAnEdit() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            try FileManager.default.removeItem(at: turn.workspace)
            let edited = try await turn.bringIn(
                json: Self.blocks.replacingOccurrences(of: "Grace alone.", with: "Grace alone, mine."),
                field: Self.field, later: 120
            )
            try await DevotionalAgentWorkspaceStore.prepare(
                libraryRootURL: root, devotionalID: turn.id, initialDraft: Self.prose, contextDocument: "# A writing\n",
                mcpConfiguration: LampAgentMCPConfiguration(
                    helperExecutableURL: root.appendingPathComponent("lamp-mcp"), libraryRootURL: root,
                    policyURL: root.appendingPathComponent("policy.json"), workspaceURL: turn.workspace
                )
            )
            #expect(try await WritingChatTurns.begin(writingID: turn.id, turnID: nil, libraryModel: model) == .unchanged)
            #expect(try await turn.stored() == edited)
            #expect(try await DevotionalAgentWorkspaceStore.readDraft(from: turn.workspace) == edited.displayMarkdown)
        }
    }

    enum Arrival: CaseIterable { case beforeTheWrite, inTheSameSecond, whileItIsStored }

    /// An edit a sync pass stored after a write is the writer's, in the prose
    /// or in the field alone, and before the list shows it: it stays, and
    /// the next write is filed. The turn then goes on from the writer's text.
    @Test(arguments: Arrival.allCases, [true, false])
    func aWritersEditBetweenTwoWritesIsKept(_ arrival: Arrival, inTheField: Bool) async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            #expect(try await turn.write(Self.page) == .take(Self.page))
            let first = try await turn.stored()
            let json = try #require(first.contentJSON), field = try #require(first.footnotes)
            func edit() async throws -> LampDevotional {
                try await turn.bringIn(
                    json: inTheField ? json : json.replacingOccurrences(of: "Grace alone.", with: "Grace alone, mine."),
                    field: inTheField ? field.replacingOccurrences(of: "Old", with: "Mine") : field,
                    later: arrival == .inTheSameSecond ? 0 : 120
                )
            }
            var edited: LampDevotional?
            defer { WritingChatTurns.testWillStore = nil }
            switch arrival {
            case .beforeTheWrite, .inTheSameSecond: edited = try await edit()
            case .whileItIsStored: WritingChatTurns.testWillStore = { edited = try await edit() }
            }
            let second = Self.page + ":8"
            guard case .keep = try await turn.write(second) else {
                Issue.record("the writer's edit was written over"); return
            }
            WritingChatTurns.testWillStore = nil
            let kept = try #require(edited)
            #expect(kept.displayMarkdown.contains("mine") == !inTheField)
            #expect(kept.footnotes?.contains("Mine") == inTheField)
            #expect(try await turn.stored() == kept)
            let history = try await DevotionalAgentRevisionStore.revisions(in: turn.workspace)
            #expect(history.filter { $0.afterMarkdown == second }.count == 1)

            #expect(try await turn.collect() == .unchanged)
            let third = kept.displayMarkdown + " Always."
            #expect(try await turn.write(third) == .take(third))
            #expect(try await turn.stored().displayMarkdown == third)
            #expect(try await turn.stored().footnotes == kept.footnotes)
        }
    }

    /// Another device renamed the writing while a write was being stored. Its
    /// body has not moved, so the write goes in, under the new title.
    @Test func aNewTitleDoesNotKeepAWriteOut() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            defer { WritingChatTurns.testWillStore = nil }
            WritingChatTurns.testWillStore = {
                _ = try await turn.bringIn(json: Self.blocks, field: Self.field, title: "Renamed", later: 120)
            }
            #expect(try await turn.write(Self.page) == .take(Self.page))
            #expect(try await turn.stored().title == "Renamed")
            #expect(try await turn.stored().displayMarkdown == Self.storedProse)
            #expect(try await turn.stored().footnotes == Self.storedField)
            // And the turn's next write follows it.
            WritingChatTurns.testWillStore = nil
            #expect(try await turn.write(Self.page + ":8") == .take(Self.page + ":8"))
            #expect(try await turn.stored().title == "Renamed")
            #expect(try await turn.stored().footnotes == Self.storedField + ":8")
        }
    }

    /// A window opened and closed while a write is stored, over a newer copy:
    /// what was typed in it goes to the history before the draft is levelled.
    @Test func typingInAWindowWhileAWriteIsRefusedIsFiled() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            defer { WritingChatTurns.testWillStore = nil }
            WritingChatTurns.testWillStore = {
                _ = try await turn.bringIn(json: Self.blocks, field: "[^1]: Mine", later: 120)
                _ = try await DevotionalAgentDraftReconciler(
                    workspace: turn.workspace, writingID: turn.id, applicationSupportURL: nil
                ).synchronize(writing: "Typed in a window", lastKnownMarker: Self.page)
            }
            guard case .keep = try await turn.write(Self.page) else {
                Issue.record("the newer copy was written over"); return
            }
            #expect(try await DevotionalAgentWorkspaceStore.readDraft(from: turn.workspace) == Self.prose)
            let history = try await DevotionalAgentRevisionStore.revisions(in: turn.workspace)
            #expect(history.contains { $0.kind == .userEdit && $0.afterMarkdown == "Typed in a window" })
        }
    }

    /// A window opened between two writes levels the draft with the writing,
    /// so the next draft has the marker and not the note, which must stay.
    @Test func aNoteStaysWhenTheDraftWasLevelledBetweenTwoWrites() async throws {
        try await withModel { model, root, _ in
            let turn = try await Turn(model, root: root) { writing($0) }
            #expect(try await turn.write(Self.page) == .take(Self.page))
            _ = try await DevotionalAgentDraftReconciler(
                workspace: turn.workspace, writingID: turn.id, applicationSupportURL: nil
            ).prepare(writing: Self.storedProse)
            let next = Self.storedProse + " Always."
            #expect(try await turn.write(next) == .take(next))
            #expect(try await turn.stored().displayMarkdown == next)
            #expect(try await turn.stored().footnotes == Self.storedField)
        }
    }

    // MARK: - The open editor

    #if DEBUG
    /// The editor of one writing in a window off the screen, in its Markdown
    /// view: the page cannot load where its folder should be a file is.
    @MainActor private final class Hosted {
        let window: NSWindow
        let host: NSHostingController<AnyView>
        var controls: LampMeasure.EditorControls?
        let recording = WritingOpenTally.Recording()

        init(_ id: String, model: LibraryModel, root: URL, defaults: UserDefaults) async throws {
            try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
            window = NSWindow(
                contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let editor = DevotionalEditorView(
                request: DevotionalEditorRequest(devotionalID: id), model: model, windowStarted: .now - .seconds(1)
            )
            host = NSHostingController(rootView: AnyView(
                editor.environmentObject(model).defaultAppStorage(defaults)
            ))
            model.writings.summaries.testRecording = recording
            recording.editorAppeared = { [weak self] in self?.controls = $0 }
            window.contentViewController = host
            window.showOffScreen()
            try await until { self.text != nil && self.recording.mounted.contains(.details) }
        }

        func until(_ condition: () -> Bool) async throws {
            while !condition() {
                try Task.checkCancellation()
                await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
                host.view.layoutSubtreeIfNeeded()
            }
        }

        private var textViews: [MeasuredTextView] {
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            return views(host.view).compactMap { $0 as? MeasuredTextView }
        }

        var text: MeasuredTextView? { textViews.first { $0.measure != nil } }

        /// Whether the Footnotes field is on screen, holding exactly this.
        func shows(field: String) -> Bool { textViews.contains { $0.measure == nil && $0.string == field } }

        func type(_ words: String, at place: Int? = nil) throws { try type(words, in: text, at: place) }

        func type(inField words: String) throws {
            try type(words, in: textViews.first { $0.measure == nil && $0.string.hasPrefix("[^") })
        }

        private func type(_ words: String, in view: MeasuredTextView?, at place: Int? = nil) throws {
            let text = try #require(view)
            text.insertText(words, replacementRange: NSRange(location: place ?? (text.string as NSString).length, length: 0))
        }

        /// Saves what the editor holds and says what came of it, as Share does.
        func save(_ id: String) async throws -> WritingStored {
            try await #require(WritingChatTurns.askStored(id).open.first).ask()
        }

        func close() {
            window.contentViewController = nil
            window.close()
        }
    }

    private func released(_ id: String) async throws {
        while WritingChatTurns.isHeld(id) || WritingChatTurns.isWatched(id) {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    /// The stored field now differs from the editor's. That must not read as
    /// a newer copy: the page would lose its note to the field as the writer
    /// typed, or a copy of the editor's own save would be made.
    @Test func aSaveLeavesTheOpenEditorAsItIs() async throws {
        try await withModel { model, root, temporary in
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            try await editor.until { editor.shows(field: Self.field) }
            try editor.type("[^2]\n\n" + Self.note)
            for more in ["", " and 3"] {
                if !more.isEmpty { try editor.type(more) }
                #expect(try await editor.save(id) == .stored)
                // The list is read again, as a sync pass has it read.
                await model.refreshNow()
                try #require(model.devotionals.first?.footnotes == Self.storedField + more)
                for _ in 0..<20 { try await editor.until { true }; await Task.yield() }
                #expect(editor.controls?.text() == Self.page + more)
                #expect(editor.text?.string == Self.page + more)
                #expect(editor.shows(field: Self.field))
                #expect(!editor.shows(field: Self.storedField + more))
                #expect(model.devotionals.map(\.id) == [id])
                #expect(model.devotionals.first?.displayMarkdown == Self.storedProse)
            }
            let stored = try await model.library.heldWriting(id: id)
            editor.close()
            try await released(id)
            #expect(try await model.library.heldWriting(id: id) == stored)
        }
    }

    /// The body is worked out off the main actor, so a letter can be typed in
    /// the Footnotes field between the field being taken for it and the row
    /// being written. It is not in that row, and must not count as saved.
    /// Typed a little later in each save, so that some fall between.
    @Test func whatIsTypedInTheFieldDuringASaveIsNotTakenForSaved() async throws {
        try await withModel { model, root, temporary in
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            try await editor.until { editor.shows(field: Self.field) }
            try editor.type("[^2]\n\n" + Self.note)
            var added = ""
            for turns in 0..<60 {
                try editor.type(".")
                let saving = Task { try await editor.save(id) }
                for _ in 0..<turns { await Task.yield() }
                try editor.type(inField: "x")
                added += "x"
                #expect(try await saving.value == .stored)
                #expect(try await editor.save(id) == .stored)
                let stored = try await model.library.heldWriting(id: id)?.footnotes
                let expected = Self.field + added + "\n\n" + Self.note + String(repeating: ".", count: turns + 1)
                try #require(stored == expected, "typed after \(turns) turns")
            }
            editor.close()
            try await released(id)
        }
    }

    /// A newer copy came in under the writer's edits, which go to a writing
    /// of their own before it is shown. The note goes with them.
    @Test func aKeptCopyHoldsTheNote() async throws {
        try await withModel { model, root, temporary in
            let id = UUID().uuidString
            let held = try await model.savePersonalDevotional(writing(id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            let newer = writing(
                id, title: "From the phone", saved: try #require(held.lastModified).addingTimeInterval(120)
            )
            try await model.library.savePersonalDevotional(newer, preserveLastModified: true)
            try editor.type("[^2]\n\n" + Self.note)
            #expect(try await editor.save(id) == .newerCopy)
            let rows = try await model.library.personalDevotionals()
            #expect(rows.count == 2)
            let copy = try #require(rows.first { $0.id != id })
            #expect(copy.title == "Opening (your edits)")
            #expect(copy.footnotes == Self.storedField)
            #expect(copy.displayMarkdown == Self.storedProse)
            #expect(editor.controls?.text() == Self.prose)
            #expect(rows.first { $0.id == id }?.title == "From the phone")
            editor.close()
            try await released(id)
        }
    }

    /// An autosave waits a while after the typing. A save made meanwhile
    /// leaves it nothing to write, and the writing its time.
    @Test func anAutosaveAfterAnotherSaveWritesNothing() async throws {
        try await withModel { model, root, temporary in
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            #expect(editor.recording.autosavesBegun == 0)
            try editor.type("[^2]\n\n" + Self.note)
            try await editor.until { editor.recording.autosavesBegun == 1 }
            #expect(try await editor.save(id) == .stored)
            let stored = try #require(try await model.library.heldWriting(id: id))
            #expect(editor.recording.autosavesOver == 0)
            try await editor.until { editor.recording.autosavesOver == 1 }
            // Answers once a save already going is over.
            #expect(try await editor.save(id) == .stored)
            #expect(try await model.library.heldWriting(id: id) == stored)
        }
    }

    /// Typed while a save is going, with the typing's own autosave due
    /// before that save ends: it follows the save. Where the save fails it
    /// is tried once more, and not over and over.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anAutosaveDueDuringASaveFollowsIt(failing: Bool) async throws {
        try await withModel { model, root, temporary in
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            var saves = 0, goesOn = false
            model.testHeldSave = {
                saves += 1
                while !goesOn { try await Task.sleep(for: .milliseconds(25)) }
                if failing { throw CocoaError(.fileWriteOutOfSpace) }
                return nil
            }
            try editor.type(" And more.")
            try await editor.until { saves == 1 }
            try editor.type(" And last.")
            try await editor.until { editor.recording.autosavesDue == 2 }
            #expect(saves == 1)
            goesOn = true
            try await editor.until { saves == 2 && editor.recording.autosavesOver == 2 }
            let words = Self.prose + " And more. And last."
            if failing {
                var turns = 0
                try await editor.until { turns += 1; return turns > 50 }
                #expect(saves == 2)
                #expect(editor.controls?.text() == words)
            } else {
                // Answers once that save is over.
                #expect(try await editor.save(id) == .stored)
                #expect(saves == 2)
                #expect(try await model.library.heldWriting(id: id)?.displayMarkdown == words)
            }
        }
    }

    /// A key can come as the editor goes over to a recovered copy, before
    /// its text view has been drawn again.
    @Test func wordsTypedAsTheEditorFollowsARecoveryAreStored() async throws {
        try await withModel { model, root, temporary in
            try await model.createEditableModule(kind: .devotional, name: "Sunday Talks")
            let module = try #require(model.editableModules.first { $0.name == "Sunday Talks" })
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id, module: module.id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            try editor.type("[^2]\n\n" + Self.note)
            try #require(try await model.library.removeEditableModuleDeletedElsewhere(
                id: module.id, kind: .devotional, ifUnchangedSince: nil))
            var typed: Result<Void, Error>?
            editor.recording.recovered = {
                typed = Result { try editor.type("More. ", at: 0) }
                #expect(editor.controls?.text() == "More. " + Self.page)
            }
            _ = try await editor.save(id)
            try #require(typed).get()
            let recovered = try #require(try await model.library.personalDevotionals().first)
            #expect(try await editor.save(recovered.id) == .stored)
            let after = try #require(try await model.library.heldWriting(id: recovered.id))
            try #require(after.displayMarkdown == "More. " + Self.storedProse)
            #expect(after.footnotes == Self.storedField)
            #expect(editor.text?.string == "More. " + Self.page)
            #expect(editor.text?.selectedRange() == NSRange(location: 6, length: 0))
        }
    }

    /// The writing's module was deleted on another device, so the save goes to
    /// a copy in My Writing and the editor follows it, with the note still on its page.
    @Test func aNoteOutlivesARecoveryAndTheSaveAfterIt() async throws {
        try await withModel { model, root, temporary in
            try await model.createEditableModule(kind: .devotional, name: "Sunday Talks")
            let module = try #require(model.editableModules.first { $0.name == "Sunday Talks" })
            let id = UUID().uuidString
            try await model.savePersonalDevotional(writing(id, module: module.id))
            await model.refreshNow()
            let editor = try await Hosted(id, model: model, root: root, defaults: temporary.defaults)
            defer { editor.close() }
            try editor.type("[^2]\n\n" + Self.note)
            try #require(try await model.library.removeEditableModuleDeletedElsewhere(
                id: module.id, kind: .devotional, ifUnchangedSince: nil))
            // The way the first is asked answers for the writing that went.
            _ = try await editor.save(id)
            let recovered = try #require(try await model.library.personalDevotionals().first)
            #expect(recovered.id != id)
            #expect(recovered.footnotes == Self.storedField)
            #expect(recovered.displayMarkdown == Self.storedProse)
            try #require(editor.controls?.text() == Self.page)

            try await editor.until { editor.text?.string == Self.page && editor.shows(field: Self.field) }
            try editor.type("More. ", at: 0)
            #expect(try await editor.save(recovered.id) == .stored)
            let after = try #require(try await model.library.heldWriting(id: recovered.id))
            #expect(after.displayMarkdown == "More. " + Self.storedProse)
            #expect(after.footnotes == Self.storedField)
            editor.close()
            try await released(recovered.id)
        }
    }
    #endif

    // MARK: - Every save

    /// The entries of core's block parser that leave a note's line out are
    /// the iPhone's. And a row takes its body and its field from one place.
    @Test func noSaveCanLeaveANoteOut() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var rows = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("replacingMarkdown("), "\(file.lastPathComponent)")
            #expect(!source.contains("blocksJSON(from"), "\(file.lastPathComponent)")
            let bodies = source.components(separatedBy: "contentJSON: body.contentJSON").count - 1
            #expect(source.components(separatedBy: "footnotes: body.footnotes").count - 1 == bodies, "\(file.lastPathComponent)")
            rows += bodies
        }
        #expect(rows == 3)
    }
}
