import AppKit
import Foundation
import LampModuleKit
import LampCore
import Testing
import SwiftUI
@testable import LampBibleMac
@testable import LampBibleMacSupport

// The harness compiles only where it can run: Debug, or LAMP_MEASURE.
#if DEBUG || LAMP_MEASURE

/// The measurement harness's parts that don't need the app running: what
/// starts it, what it refuses, the deck it measures on, and that the script
/// launching it names the same measures.
@MainActor @Suite(.serialized)
struct LampMeasureTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("open-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func fixturesRoundTripWithFixedSizesAndInlineJPEGs() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root)
        let cases: [(LampMeasure.OpenFixture, Int, Int)] = [
            (.small, 6208, 0), (.large, 310498, 0), (.pictures, 7398, 40), (.largePictures, 311688, 40),
        ]
        for (fixture, bytes, pictures) in cases {
            let input = try fixture.writing(root: root)
            _ = try await library.savePersonalDevotional(input)
            let all = try await library.personalDevotionals()
            let writing = try #require(all.first { $0.id == fixture.id })
            #expect(writing.content.utf8.count == bytes)
            #expect(writing.content.components(separatedBy: "![Picture](media/").count - 1 == pictures)
            let references = try JSONDecoder().decode([LampMediaReference].self, from: Data((writing.mediaJSON ?? "[]").utf8))
            #expect(references.count == pictures)
            let map = TipTapEditorCoordinator(mediaScopeID: fixture.id).mediaMap(
                scopeID: fixture.id, scope: .devotional, references: references, libraryRootURL: root
            )
            var files = Set<URL>()
            for ref in references {
                #expect(writing.content.contains("](media/\(ref.id))"))
                let url = try #require(map[ref.id].flatMap(URL.init(string:)))
                let data = try Data(contentsOf: url)
                #expect(data.starts(with: [0xff, 0xd8]))
                #expect(data.count == ref.size)
                let image = try #require(NSBitmapImageRep(data: data))
                #expect(image.pixelsWide == 640 && image.pixelsHigh == 480)
                files.insert(url)
            }
            #expect(files.count == pictures)
        }
    }

    @Test func eachLaunchNotesAndRepairsChangedFixturesInTheLoadedLibrary() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.reseed.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let fixture = LampMeasure.OpenFixture.small
        let changed = "Tt" + fixture.content.dropFirst()
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: fixture.id, moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Changed", content: changed, isEditable: true
        ))
        await model.refreshNow()
        try #require(model.devotionals.first?.content == changed)
        let file = root.appendingPathComponent("probe.jsonl")
        let recorder = try LampMeasure.Recorder(.init(measure: "writing-place-open", output: file))
        try await LampMeasure.prepareOpenFixtures(model: model, recorder: recorder)
        let stored = try await model.library.personalDevotionals()
        for item in LampMeasure.OpenFixture.allCases {
            #expect(stored.first { $0.id == item.id }?.content == item.content)
            #expect(model.devotionals.first { $0.id == item.id }?.content == item.content)
        }
        #expect(model.devotionals.first { $0.id == "lamp-measure-start" }?.content == fixture.content)
        let lines = try Data(contentsOf: file).split(separator: 10).compactMap {
            try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
        let note = try #require(lines.first { $0["changed fixture"] as? String == fixture.id })
        #expect(note["kind"] as? String == "note")
        #expect(note["offset"] as? Int == 1)
        #expect((note["actual"] as? [Int])?.first == 116)
        #expect((note["expected"] as? [Int])?.first == 104)
    }

    @Test func aMissingEditorTurnFailsOnlyAfterRemovingTheProbeKey() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try LampMeasure.Recorder(.init(measure: "writing-place-open", output: root.appendingPathComponent("probe.jsonl")))
        var removed = false
        let recording = WritingOpenTally.Recording()
        await WritingOpenTally.$testRecording.withValue(recording) {
            for stage in [WritingPaneOpening.Stage.ground, .list, .toolbar] {
                recording.tally.mark(stage)
                recording.tally.finishTurn(ms: 1)
            }
            let watch = LampMeasure.TurnWatch()
            do {
                _ = try await LampMeasure.finishOpenProbe(
                    visit: "warm ", watch: watch, sample: recorder.begin(),
                    removeKey: {
                        await withCheckedContinuation { continuation in
                            onNextIdle { _ in removed = true; continuation.resume() }
                        }
                    },
                    recordTotals: { #expect(removed) }
                )
                Issue.record("A missing editor turn was accepted")
            } catch {
                #expect(String(describing: error) == "missing writing stage: editor")
                #expect(removed)
            }
        }
    }

    @Test func editorBodyRowMissAndCompanionReadsCountOnMain() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.open.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let writing = try LampMeasure.OpenFixture.small.writing(root: root)
        let editor = DevotionalEditorView(request: DevotionalEditorRequest(devotionalID: writing.id), model: model)
        for name in ["First.md", "Second.md"] {
            try Data("Text".utf8).write(to: root.appendingPathComponent(name))
        }
        let recording = WritingOpenTally.Recording()
        let hosted = WritingOpenTally.Recording()
        model.writings.summaries.testRecording = hosted
        try WritingOpenTally.$testRecording.withValue(recording) {
            // A different task can be measuring when SwiftUI draws our
            // editor. Only the pane's own recording should see this body.
            _ = editor.body
            #expect(hosted.tally.editorBodies == 1)
            #expect(recording.tally.editorBodies == 0)
            _ = WritingRowSummaries().entry(made: writing)
            #expect(recording.tally.rowSummaries == 1)
            #expect(recording.tally.fields["row summary ms on main"] is Double)
            let read = WorkspaceRead.of(root, handOpened: [])
            let companions = try read.companions.get()
            #expect(companions.count == 2)
            #expect(recording.tally.wholeFileReads == 2)
        }
    }

    #if DEBUG
    /// Evaluate the real body and its counter, without mounting the page
    /// or claiming the writing in the process-wide editor registry.
    private struct EditorBody: View {
        let request: DevotionalEditorRequest
        let model: LibraryModel

        var body: some View {
            let _ = DevotionalEditorView(request: request, model: model).body
            Color.clear
        }
    }

    enum Start: CaseIterable { case draft, requested, layoutClearsSelection }

    /// SwiftUI redraws every row, without asking whether it changed, until it
    /// has set up its comparison for the row's type. That happens off the main
    /// thread at the type's first use in a process, and is late on a busy
    /// machine. A test that counts rows waits here for the first redraw that
    /// leaves them alone. Turns are counted, not timed.
    private func waitUntilRowsAreCompared(_ model: LibraryModel, defaults: UserDefaults) async throws {
        var drawn = 0
        func list() -> some View {
            DevotionalsView(
                requestedWriting: .constant(nil), requestedNewWriting: .constant(nil),
                showImporter: {}, openReference: { _ in }, places: WritingPlaces(), listOnly: true, rowDrawn: { _, _ in drawn += 1 }
            ).environmentObject(model).defaultAppStorage(defaults)
        }
        let host = NSHostingView(rootView: list())
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 430, height: 720),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        var compared = false
        for _ in 0..<2000 where !compared {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
            let before = drawn
            host.rootView = list()
            host.layoutSubtreeIfNeeded()
            compared = before > 0 && drawn == before
        }
        try #require(compared, "an unchanged row is always redrawn")
    }

    /// Sample at the pane's own commit boundary, before it can advance.
    /// Starting with a draft leaves the first list choice no quiet period.
    @Test(arguments: Start.allCases)
    func thePaneCommitsGroundAndHighlightBeforeBuildingTheEditor(start: Start) async throws {
        let startDraft = start == .draft
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.pane.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Chosen", content: "Opening words", isEditable: true
        ))
        for index in 1..<36 {
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: UUID().uuidString, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Another writing \(index)", content: "Opening words", isEditable: true
            ))
        }
        await model.refreshNow()
        await model.writings.summaries.batch?.value
        try #require(model.devotionals.count == 36)
        try await waitUntilRowsAreCompared(model, defaults: temporary.defaults)
        var hostedIDs = Set<String>()
        var listedIDs = Set<String>()
        var rows: [Int] = []
        var hosts: [Int] = []
        let recording = WritingOpenTally.Recording()
        model.writings.summaries.testRecording = recording
        var previousBodies = 0
        var previousHosts = 0
        var previous = 0
        var cleared = false
        var frames: [WritingPaneOpening.Stage] = []
        var bodies: [Int] = []
        var draft = startDraft ? DevotionalEditorRequest() : nil
        var requested: WritingDestination? = WritingDestination(id: LampExactID(id))
        var shown: [String?] = []
        var identities = Set<String>()
        var shownBy: [(ids: [String?], identities: Set<String>)] = []
        let pane = DevotionalsView(
            requestedWriting: Binding(get: { requested }, set: { requested = $0 }),
            requestedNewWriting: Binding(get: { draft }, set: { draft = $0 }),
            showImporter: {}, openReference: { _ in }, places: WritingPlaces(),
            rowDrawn: { id, _ in hostedIDs.insert(id) },
            paneProbe: .init(editor: { request in
                shown.append(request.devotionalID)
                identities.insert(request.editorIdentity)
                return AnyView(EditorBody(request: request, model: model))
            }, committed: { stage, select in
                if stage == .list { listedIDs = hostedIDs }
                let totalHosts = recording.tally.rowHosts
                hosts.append(totalHosts - previousHosts)
                previousHosts = totalHosts
                let total = recording.tally.rowBodies
                rows.append(total - previous)
                previous = total
                frames.append(stage)
                shownBy.append((shown, identities))
                bodies.append(recording.tally.editorBodies - previousBodies)
                if startDraft, stage == .editor, frames.count == 4 {
                    previousBodies = recording.tally.editorBodies
                    select(id)
                }
            }, layingOutList: { selection in
                // Clear either the first requested row or the choice
                // replacing a draft, before its highlight commits.
                if start != .requested, !cleared, selection.wrappedValue == id {
                    cleared = true
                    selection.wrappedValue = nil
                }
            })
        ).environmentObject(model).defaultAppStorage(temporary.defaults)
        let watch = LampMeasure.TurnWatch()
        watch.start { recording.tally.finishTurn(ms: $0) }
        defer { watch.stop() }
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: start == .requested ? 4200 : 740),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: pane)
        window.showOffScreen()
        var expected: [WritingPaneOpening.Stage] = [.ground, .list, .toolbar, .editor]
        if startDraft { expected += [.highlight, .editor] }
        for _ in 0..<20 where frames.count < expected.count {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        if start != .requested { #expect(cleared) }
        try #require(frames == expected)
        // A normal viewport hosts only part of the list, sometimes
        // asking twice for a row. The tall one fits every writing.
        #expect(!listedIDs.isEmpty)
        #expect(rows[1] == listedIDs.count)
        if start == .requested { #expect(listedIDs == Set(model.devotionals.map(\.id))) }
        for index in frames.indices.dropFirst(2) {
            #expect(hosts[index] <= 1, "\(frames[index]) rebuilt row hosts")
            #expect(rows[index] <= 1, "\(frames[index]) rebuilt rows")
        }
        #expect(draft == nil && requested == nil)
        #expect(shown.last == id)
        #expect(Array(bodies.prefix(3)) == [0, 0, 0])
        #expect(bodies[3] > 0)
        if startDraft {
            #expect(shown.first == .some(nil))
            // The draft's editor may be redrawn meanwhile: a busy machine can
            // be late to set up its comparison.
            #expect(!shownBy[4].ids.contains(id) && shownBy[4].identities.count == 1)
            #expect(bodies[5] > 0)
        }
        let turns = recording.tally.stages
        #expect(turns["ground"]?["row bodies"] == 0)
        #expect((turns["list"]?["row bodies"] ?? 0) > 0)
        for stage in frames { #expect(turns[stage.rawValue]?["turn ms"] != nil) }
    }

    /// The next page may be ready as the pane builds it. Observe the stage
    /// there too, before SwiftUI sends the pane's change notifications.
    @Test(arguments: [false, true])
    func booksToTheSameWritingTwice(stillSaving: Bool) async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.reentry.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let writing = try LampMeasure.OpenFixture.small.writing(root: root)
        _ = try await model.library.savePersonalDevotional(writing)
        await model.refreshNow()
        var requested: WritingDestination?
        var frames: [WritingPaneOpening.Stage] = []
        var mounted: String?
        var warm = false
        let places = WritingPlaces()
        let watch = LampMeasure.TurnWatch()
        let pane = DevotionalsView(
            requestedWriting: Binding(get: { requested }, set: { requested = $0 }),
            requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: places,
            paneProbe: .init(editor: { request in
                // End the warm observation at construction, before another
                // idle can rescue a late frame notification.
                if warm, mounted == nil { watch.stop() }
                mounted = request.devotionalID
                return AnyView(EditorBody(request: request, model: model))
            }, committed: { stage, _ in
                if stage != .editor { #expect(mounted == nil) }
                frames.append(stage)
            })
        )
        func section(_ selected: LibrarySection) -> some View {
            Group {
                if selected == .books {
                    BookModulesView(showImporter: {}, openReference: { _ in })
                } else {
                    pane
                }
            }.environmentObject(model).defaultAppStorage(temporary.defaults)
        }
        let host = NSHostingView(rootView: section(.books))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        window.showOffScreen()
        func commit() async {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        for visit in 0..<2 {
            warm = visit == 1
            host.rootView = section(.books)
            await commit()
            if warm { #expect(places.left?.id.string == writing.id && requested == nil) }
            requested = WritingDestination(id: LampExactID(writing.id))
            mounted = nil
            frames = []
            let recording = WritingOpenTally.Recording()
            model.writings.summaries.testRecording = recording
            let hold = warm && stillSaving
                ? WritingChatTurns.hold(writing.id, revision: .distantPast, digest: nil) : nil
            defer { hold?.release() }
            watch.start { recording.tally.finishTurn(ms: $0) }
            defer { watch.stop() }
            host.rootView = section(.devotionals)
            for _ in 0..<20 where frames.last != .editor { await commit() }
            try #require(frames == [.ground, .list, .toolbar, .editor])
            if let hold {
                #expect(mounted == nil)
                #expect(recording.tally.stages["editor"] == nil)
                hold.release()
                for _ in 0..<20 where frames.count < 6 { await commit() }
                try #require(frames.suffix(2) == [.highlight, .editor])
            }
            #expect(mounted == writing.id)
            #expect(requested == nil)
            let turns = recording.tally.stages
            for frame in frames { #expect(turns[frame.rawValue] != nil) }
        }
    }

    private func descendant<T: NSView>(_ type: T.Type, in root: NSView?, matching: (T) -> Bool = { _ in true }) -> T? {
        guard let root else { return nil }
        if let match = root as? T, matching(match) { return match }
        for child in root.subviews {
            if let match = descendant(type, in: child, matching: matching) { return match }
        }
        return nil
    }

    private var keyboardEditor: some View {
        MarkdownTextEditor(text: .constant("Opening words"), selection: .constant(NSRange(location: 0, length: 0)))
    }

    enum Choice: CaseIterable { case step, draft, deselected, floating, details }

    @Test(arguments: Choice.allCases)
    func coveringAnEditorReleasesTheKeysAndOnlyTheLastStepMounts(choice: Choice) async throws {
        let draft = choice == .draft
        let floating = choice == .floating
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.keys.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let ids = (0..<4).map { _ in UUID().uuidString }
        for (index, id) in ids.enumerated() {
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Writing \(index)", content: "Opening words", isEditable: true
            ))
        }
        await model.refreshNow()
        await model.writings.summaries.batch?.value
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: floating ? 760 : 1200, height: 740),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        // Put the whole burst in the past so the real run loop needn't
        // wait. Check the deadline on the actual frame it commits.
        let instant = ContinuousClock.now - .seconds(1)
        var requested: WritingDestination? = WritingDestination(id: LampExactID(ids[0]))
        var mounted: [String?] = []
        var field: NSView?
        var editors = 0
        var highlights = 0
        let host = CommandPaletteWindows.Host(kind: .library)
        let tabs = LampMenuContext.Tabs(kind: .document, count: 2)
        var tabSteps = 0
        let tab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        func down() {
            let key = String(UnicodeScalar(NSDownArrowFunctionKey)!)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 125)!
            (window.firstResponder as? NSTableView)?.keyDown(with: event)
        }
        var table: NSTableView?
        let pane = DevotionalsView(
            requestedWriting: Binding(get: { requested }, set: { requested = $0 }),
            requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: WritingPlaces(),
            paneProbe: .init(editor: { request in
                let surface = choice == .details
                    ? AnyView(TextField("Title", text: .constant("Outgoing title")))
                    : AnyView(keyboardEditor)
                return AnyView(surface.onAppear { mounted.append(request.devotionalID) }
                    .modifier(StepsTabs(tabs: tabs, step: { _ in tabSteps += 1 }, close: { false })))
            }, committed: { _, _ in }, choiceTime: instant, commands: { frame, next, new, selection, toggle in
                if floating, frame.stage == .toolbar, mounted.isEmpty {
                    toggle()
                }
                if frame.stage == .highlight {
                    highlights += 1
                    #expect(host.tabs == nil)
                    _ = window.performKeyEquivalent(with: tab)
                    #expect(window.firstResponder !== field)
                    #expect(mounted == [ids[0]])
                    #expect(frame.earliestCommit == (draft ? nil : instant + WritingChoiceSettle.quietPeriod))
                    if floating {
                        #expect(window.firstResponder === table)
                        if highlights < 2 { down() }
                    } else if !draft, highlights < 3 { next() }
                }
                guard frame.stage == .editor else { return }
                editors += 1
                #expect(host.tabs == tabs)
                guard editors == 1 else { return }
                if choice == .details {
                    guard let title = descendant(NSTextField.self, in: window.contentView,
                                                 matching: { $0.stringValue == "Outgoing title" }) else {
                        Issue.record("Missing title")
                        return
                    }
                    #expect(window.makeFirstResponder(title))
                    field = title.currentEditor()
                    #expect(field != nil && window.firstResponder === field)
                    next()
                    #expect(window.firstResponder !== field)
                    return
                }
                field = descendant(NSTextView.self, in: window.contentView)
                guard let outgoing = field else { Issue.record("Missing editor"); return }
                if floating {
                    table = descendant(NSTableView.self, in: window.contentView)
                    guard let table else { Issue.record("Missing list"); return }
                    let overlap = outgoing.convert(table.visibleRect, from: table)
                    #expect(!overlap.isEmpty && outgoing.bounds.contains(overlap))
                    #expect(window.makeFirstResponder(table))
                    down()
                    #expect(window.firstResponder === table)
                    return
                }
                if choice == .deselected {
                    selection.wrappedValue = nil
                    #expect(selection.wrappedValue == nil)
                }
                #expect(window.makeFirstResponder(outgoing))
                #expect(window.firstResponder === outgoing)
                if draft { new() } else { next() }
                #expect(window.firstResponder !== outgoing)
            })
        ).environmentObject(model).defaultAppStorage(temporary.defaults).environment(\.commandHost, host)
        window.contentView = NSHostingView(rootView: pane.transaction { $0.disablesAnimations = true })
        window.showOffScreen()
        for _ in 0..<20 where editors < 2 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        #expect(tabSteps == 0)
        #expect(highlights == (draft ? 1 : floating ? 2 : 3))
        #expect(editors == 2)
        #expect(mounted == [ids[0], draft ? nil : ids[floating ? 2 : 3]])
    }

    @Test func repeatedShortcutsOpenOnlyTheLastInstalledWriting() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.readSteps.")
        defer { temporary.remove() }
        let library = LampLibrary(rootURL: root)
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let ids = (0..<4).map { "installed-\($0)" }
        for id in ids {
            _ = try await library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                title: id, content: "Opening words"))
            let document = try await library.personalDevotionalDocument(id: id)
            let file = root.appendingPathComponent(document.suggestedModuleFilename)
            _ = try LampModuleCompiler().compile(data: document.jsonData, sourceFilename: document.suggestedJSONFilename,
                                                 destinationURL: file)
            _ = try await library.install(from: file)
            try await library.deletePersonalDevotional(id: id)
        }
        await model.refreshNow()
        await model.writings.summaries.batch?.value
        try #require(model.devotionals.count == 4 && model.devotionals.allSatisfy { !$0.isEditable })
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        // Go's step pair, as the menu has it.
        let host = CommandPaletteWindows.Host(kind: .library)
        let registry = CommandPaletteWindows.Registry(keyWindow: { window }, windows: { [window] })
        registry.register(host, in: window)
        var requested: WritingDestination? = WritingDestination(id: LampExactID(ids[0]))
        var opened: [String?] = []
        var highlights: [String?] = []
        let instant = ContinuousClock.now - .seconds(1)
        let pane = DevotionalsView(
            requestedWriting: Binding(get: { requested }, set: { requested = $0 }),
            requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: WritingPlaces(),
            paneProbe: .init(editor: { _ in AnyView(EmptyView()) }, committed: { _, _ in },
                             choiceTime: instant, commands: { frame, _, _, selection, _ in
                switch frame.stage {
                case .editor:
                    opened.append(selection.wrappedValue)
                    guard opened.count == 1 else { return }
                case .highlight:
                    highlights.append(selection.wrappedValue)
                    #expect(frame.earliestCommit == instant + WritingChoiceSettle.quietPeriod)
                    guard highlights.count < 3 else { return }
                default: return
                }
                #expect(registry.steps?.kind == .writing)
                registry.step(.pair(forward: true))
            })
        ).environmentObject(model).environment(\.commandHost, host).defaultAppStorage(temporary.defaults)
        window.contentView = NSHostingView(rootView: pane.transaction { $0.disablesAnimations = true })
        window.showOffScreen()
        for _ in 0..<20 where opened.count < 2 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        #expect(highlights == Array(ids.dropFirst()))
        #expect(opened == [ids[0], ids[3]])
        #expect(registry.steps == .init(.writing, .init(previous: true)))
    }

    @Test func onlyTheCurrentEditorCommitAddsOnePart() {
        var mount = WritingEditorMount.page
        mount.committed(.status)
        #expect(mount == .page)
        mount.committed(.page)
        mount.committed(.page)
        #expect(mount == .format)
        mount.committed(.format)
        #expect(mount == .status)
        mount.committed(.status)
        #expect(mount == .fields)
        mount.committed(.fields)
        #expect(mount == .metadata)
        mount.committed(.metadata)
        mount.committed(.details)
        #expect(mount == .details)
    }

    @Test func aFailedVisualPageEndsOpeningAndCannotBeReselected() {
        let page = WritingVisualPage()
        #expect(page.unavailableReason(isMarkdown: true) == nil)
        #expect(page.unavailableReason(isMarkdown: false) == "Plain text files use the Markdown editor")
        #expect(!page.finishedOpening)
        page.loadFailed()
        #expect(!WritingTextProgress.shows(elapsed: .seconds(1), ready: page.finishedOpening))
        page.loaded()
        #expect(page.unavailableReason(isMarkdown: true) == "The visual editor couldn't load this writing")
    }

    @Test func neitherSurfaceMountsBeforeTheWritingIsLoaded() {
        let page = WritingVisualPage()
        var mounted: [String] = []
        func surfaces(_ loaded: Bool) -> some View {
            page.surfaces(hasLoaded: loaded, isMarkdown: true, documentID: nil, showsMarkdown: true) {
                let _ = mounted.append("visual")
                Color.clear
            } markdown: {
                let _ = mounted.append("markdown")
                Color.clear
            }
        }
        _ = surfaces(false)
        #expect(mounted.isEmpty)
        _ = surfaces(true)
        #expect(mounted == ["visual", "markdown"])
    }

    @Test func aFailedCompanionKeepsProseVisualAndMarkdownMounted() throws {
        let page = WritingVisualPage()
        func surfaces() -> some View {
            page.surfaces(hasLoaded: true, isMarkdown: true, documentID: "notes.md", showsMarkdown: true) {
                Color.clear
            } markdown: {
                keyboardEditor
            }
        }
        let host = NSHostingView(rootView: surfaces())
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        host.layoutSubtreeIfNeeded()
        let text = try #require(descendant(NSTextView.self, in: host))
        page.loadFailed(documentID: "notes.md")
        host.rootView = surfaces()
        host.layoutSubtreeIfNeeded()
        #expect(descendant(NSTextView.self, in: host) === text)
        #expect(page.unavailableReason(isMarkdown: true, documentID: "notes.md") != nil)
        #expect(page.unavailableReason(isMarkdown: true) == nil)
    }

    @Test func aPendingSnippetReservesOneLineAndAnEmptyOneNone() {
        func rowHeight(_ snippet: some View) -> CGFloat {
            NSHostingView(rootView: VStack(spacing: 3) {
                Color.clear.frame(height: 10)
                snippet
                Color.clear.frame(height: 10)
            }.frame(width: 240)).fittingSize.height
        }
        func height(_ entry: WritingRowSummaries.Entry?) -> CGFloat {
            rowHeight(WritingRowSnippet(entry: entry))
        }
        let stats = WritingStatistics.measuring(markdown: "Words")
        let one = height(.init(snippet: "Words", statistics: stats))
        let two = height(.init(snippet: "One\nTwo", statistics: stats))
        let original = Text("Words").font(.system(size: LampMetrics.listDetailSize)).lineLimit(2).lineSpacing(1)
        #expect(one == rowHeight(original))
        #expect(height(nil) == one)
        #expect(height(.init(snippet: nil, statistics: stats)) == rowHeight(EmptyView()))
        #expect(two > one)
    }

    @Test func progressWaitsForSlowWritingText() {
        #expect(!WritingTextProgress.shows(elapsed: .milliseconds(299), ready: false))
        #expect(WritingTextProgress.shows(elapsed: .milliseconds(300), ready: false))
        #expect(WritingTextProgress.shows(elapsed: .seconds(1), ready: false))
        #expect(!WritingTextProgress.shows(elapsed: .milliseconds(300), ready: true))
        #expect(!WritingTextProgress.shows(elapsed: .seconds(1), ready: true))
    }

    @Test func coldWritingListFillsEveryRowOffMain() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.rows.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        for id in ["one", "two", "three"] {
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: id, content: "Opening words for " + id, isEditable: true
            ))
        }
        await model.refreshNow()
        let rows = model.devotionals
        try #require(rows.count == 3)
        let summaries = model.writings.summaries
        await summaries.batch?.value
        try #require(rows.allSatisfy { summaries.slot(for: $0).entry != nil })
        summaries.reset()

        var pending = Set<String>()
        var filled = [String: WritingRowSummaries.Entry]()
        let list = DevotionalsView(
            requestedWriting: .constant(nil), requestedNewWriting: .constant(nil),
            showImporter: {}, openReference: { _ in }, places: WritingPlaces(), listOnly: true,
            rowDrawn: { id, entry in
                if let entry { filled[id] = entry } else { pending.insert(id) }
            }
        ).environmentObject(model).defaultAppStorage(temporary.defaults)
        let recording = WritingOpenTally.Recording()
        model.writings.summaries.testRecording = recording
        let host = NSHostingView(rootView: list)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 430, height: 720),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(pending == Set(rows.map(\.id)))
        #expect(recording.tally.rowSummaries == 0)
        let batch = try #require(summaries.batch)
        await batch.value
        // The rows observe their slots, so they redraw on a later turn of the
        // main run loop: give it a bounded number of turns, counted, not timed.
        for _ in 0..<100 where filled.count < rows.count {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        for row in rows {
            #expect(filled[row.id]?.snippet == row.content)
            #expect(filled[row.id]?.statistics.wordCount == 4)
        }
        #expect(recording.tally.rowSummaries == 0)
        #expect(recording.tally.rowSummaryMilliseconds == 0)
    }
    #endif

    @Test func openingPreparesTheWholeWritingOffMain() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let writing = try LampMeasure.OpenFixture.largePictures.writing(root: root)
        let load = await confirmation("prepared off main") { ran in
            await WritingEditorLoad.prepare(writing, root: root) {
                #expect(!Thread.isMainThread)
                ran()
            }
        }
        #expect(load.digest == LampAgentRemoteWritingRevision.digest(of: writing))
        #expect(load.page.markdown == writing.content)
        #expect(load.page.media.references.count == 40)
        #expect(load.page.map["picture-39"]?.hasSuffix("/picture-39.jpg") == true)
        let file = try #require(load.page.map["picture-39.jpg"].flatMap(URL.init(string:)))
        let rich = try #require(load.page.map["picture-39"].flatMap(URL.init(string:)))
        #expect(file.resolvingSymlinksInPath() == rich.resolvingSymlinksInPath())
        let argument = try JSONDecoder().decode(String.self, from: Data(load.page.argument.utf8))
        #expect(argument == LampPortableDevotionalMedia.editorMarkdown(from: writing.content))
    }

    @Test func anotherWritingsPublicationKeepsThePreparedPage() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.publish.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let writing = try LampMeasure.OpenFixture.small.writing(root: root)
        try await model.library.savePersonalDevotional(writing)
        await model.refreshNow()
        let revision = model.devotionalsRevision
        var attempts = 0
        var opened: String?
        await WritingEditorLoad.open(id: writing.id, in: model, active: { true }, beforeApplying: {
            attempts += 1
            guard attempts == 1 else { return }
            do {
                try await model.library.savePersonalDevotional(LampDevotional(
                    id: UUID().uuidString, moduleID: writing.moduleID, moduleName: writing.moduleName,
                    title: "Another", content: "Elsewhere", isEditable: true
                ))
                await model.refreshNow()
            } catch { Issue.record(error) }
        }) { opened = $0?.page.markdown }
        #expect(model.devotionalsRevision != revision)
        #expect(attempts == 1)
        #expect(opened == writing.content)
    }

    @Test func releaseWakesEveryWaiterAndCancellationRemovesOnlyItsOwn() async throws {
        let id = UUID().uuidString
        let first = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        let last = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        defer { first.release(); last.release() }
        // The task stays on this actor until it has registered or returned.
        func wait() async -> Task<Void, Never> {
            var task: Task<Void, Never>!
            await withCheckedContinuation { started in
                task = Task { @MainActor in
                    started.resume()
                    await WritingChatTurns.waitUntilReleased(id)
                }
            }
            return task
        }
        let a = await wait(), b = await wait(), c = await wait()
        defer { a.cancel(); b.cancel(); c.cancel() }
        try #require(WritingChatTurns.waitingToOpen(id) == 3)
        first.release()
        WritingChatTurns.mayOpen(id)
        #expect(WritingChatTurns.waitingToOpen(id) == 3)
        b.cancel()
        await b.value
        #expect(WritingChatTurns.waitingToOpen(id) == 2)
        // Release wins the race with the cancellation handler queued on this actor.
        let racing = await wait()
        racing.cancel()
        last.release()
        await racing.value
        try #require(WritingChatTurns.waitingToOpen(id) == 0)
        await a.value
        await c.value
        await WritingChatTurns.waitUntilReleased(id)
    }

    @Test func aReplacementDuringPreparationWinsEvenInTheSameSecond() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.open.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func row(_ body: String) -> LampDevotional {
            LampDevotional(id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                           title: "Held", content: body, lastModified: date, isEditable: true)
        }
        try await model.library.savePersonalDevotional(row("Old"), preserveLastModified: true)
        await model.refreshNow()
        let first = try #require(model.devotionals.first)
        var attempts = 0
        var applied: [WritingEditorLoad] = []
        await WritingEditorLoad.open(id: id, in: model, active: { true }, beforeApplying: {
            attempts += 1
            guard attempts == 1 else { return }
            do {
                try await model.library.savePersonalDevotional(row("New"), preserveLastModified: true)
                await model.refreshNow()
            } catch { Issue.record(error) }
        }) { if let load = $0 { applied.append(load) } }
        let current = try #require(model.devotionals.first)
        #expect(first.lastModified == current.lastModified)
        #expect(attempts == 2)
        #expect(applied.map(\.page.markdown) == ["New"])
        #expect(applied.first?.writing == current)
        #expect(applied.first?.digest == LampAgentRemoteWritingRevision.digest(of: current))
    }

    @Test func aReopenWaitsForThePreviousEditorsLastSave() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.reopen.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        func row(_ words: String) -> LampDevotional {
            LampDevotional(id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                           title: "Held", content: words, isEditable: true)
        }
        try await model.library.savePersonalDevotional(row("Before"))
        await model.refreshNow()
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        hold.leave()
        defer { hold.release() }
        var save: Task<Void, Never>?
        var attempts = 0
        var opened: String?
        await WritingEditorLoad.open(id: id, in: model, active: {
            // The leaving editor's read finishes on the next suspension.
            if save == nil {
                save = Task { @MainActor in
                    defer { hold.release() }
                    #expect(WritingChatTurns.waitingToOpen(id) == 1)
                    do { try await model.savePersonalDevotional(row("Last typing")) }
                    catch { Issue.record(error) }
                }
            }
            return true
        }, beforeApplying: {
            attempts += 1
            await save?.value
        }) { opened = $0?.page.markdown }
        #expect(attempts == 1)
        #expect(opened == "Last typing")
    }

    @Test func onlyTheLastOpenCanLandWhenReturningToA() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.open.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let a = UUID().uuidString, b = UUID().uuidString
        for id in [a, b] {
            try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: id, content: "Writing " + id, isEditable: true
            ))
        }
        await model.refreshNow()
        var applied: [String] = []
        var leaving = false
        // A is cancelled while preparing. B leaves (as on quit) without
        // cancellation. Both finish after the return to A.
        let first = Task { @MainActor in
            await WritingEditorLoad.open(id: a, in: model, active: { true }, beforeApplying: {
                withUnsafeCurrentTask { $0?.cancel() }
                await Task { @MainActor in
                    await WritingEditorLoad.open(id: b, in: model, active: { !leaving }, beforeApplying: {
                        leaving = true
                        await WritingEditorLoad.open(id: a, in: model, active: { true }) {
                            applied.append($0?.page.markdown ?? "draft")
                        }
                    }) { _ in applied.append("B") }
                }.value
            }) { _ in applied.append("first A") }
        }
        await first.value
        #expect(applied == ["Writing " + a])
    }

    @Test func pageConstructionAndHandOffsCountOnlyIssuedCommands() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let writing = try LampMeasure.OpenFixture.small.writing(root: root)
        let load = await WritingEditorLoad.prepare(writing, root: root)
        let recording = WritingOpenTally.Recording()
        try WritingOpenTally.$testRecording.withValue(recording) {
            let cache = root.appendingPathComponent(".TipTapEditor")
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: cache.appendingPathComponent("index.html"))
            let page = TipTapEditorPool().page(libraryRootURL: root, compact: false)
            #expect(recording.tally.pagesMade == 1)
            #expect(recording.tally.bundleReads == 2)
            let editor = TipTapEditorCoordinator(mediaScopeID: "probe")
            editor.seed(load.page)
            editor.setContent(load.page.markdown)
            editor.attach(page)
            #expect(recording.tally.pageLoads == 0)
            editor.becomeReady()
            #expect(recording.tally.pageLoads == 1)
            #expect(recording.tally.setContentCalls == 0)
            #expect(recording.tally.readBacks == 1)
            #expect(recording.tally.bytesHanded == writing.content.utf8.count)
            // A later edit still replaces this document in place.
            editor.setContent("é ![A](lamp-media://probe/file.jpg)")
            #expect(recording.tally.pageLoads == 1)
            #expect(recording.tally.setContentCalls == 1)
            #expect(recording.tally.readBacks == 2)
            #expect(recording.tally.bytesHanded == writing.content.utf8.count + "é ![A](media/file.jpg)".utf8.count)
            page.webView.isHidden = false
            page.markUnfitForReuse()
            editor.detach()
            #expect(page.webView.isHidden)
        }
    }

    @Test func anOrdinaryLaunchStartsNothing() {
        #expect(LampMeasure.launch(from: ["/Applications/Lamp Bible.app/Contents/MacOS/Lamp Bible"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure", "studio-edit"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure-output", "/tmp/x.jsonl"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure"]) == nil)
    }

    @Test func aMeasuringLaunchNamesItsMeasureAndFile() {
        let launch = LampMeasure.launch(from: [
            "Lamp Bible", "-sync.provider", "off", "--lamp-measure", "studio-drag",
            "--lamp-measure-output", "/tmp/out.jsonl",
        ])
        #expect(launch == LampMeasure.Launch(measure: "studio-drag", output: URL(fileURLWithPath: "/tmp/out.jsonl")))
    }

    @Test func itMeasuresOnlyInsideTheHomeItWasGiven() throws {
        let files = FileManager.default
        let top = files.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: top) }
        func folder(_ path: String) throws -> URL {
            let url = top.appendingPathComponent(path, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let real = try folder("real").path
        let own = try folder("real/Library/Application Support/Lamp Bible/Library")
        let home = try folder("home").path
        let clone = try folder("home/Library/Application Support/Lamp Bible/Library")
        #expect(LampMeasure.isScratchLibrary(clone, fixedHome: home, realHome: real))
        #expect(LampMeasure.isScratchLibrary(clone, fixedHome: home + "/", realHome: real))
        // No fixed home, or the user's own: the real library.
        #expect(!LampMeasure.isScratchLibrary(clone, fixedHome: nil, realHome: real))
        #expect(!LampMeasure.isScratchLibrary(clone, fixedHome: "", realHome: real))
        #expect(!LampMeasure.isScratchLibrary(own, fixedHome: real, realHome: real))
        #expect(!LampMeasure.isScratchLibrary(own, fixedHome: "/", realHome: real))
        // A library beside the fixed home, sharing its name's start.
        let beside = try folder("home2/Library/Application Support/Lamp Bible/Library")
        #expect(!LampMeasure.isScratchLibrary(beside, fixedHome: home, realHome: real))
        // A link on the way that leads out of the home: refused, however
        // the path reads.
        let support = try folder("linked/Library/Application Support")
        try files.createSymbolicLink(
            at: support.appendingPathComponent("Lamp Bible"),
            withDestinationURL: URL(fileURLWithPath: real).appendingPathComponent("Library/Application Support/Lamp Bible")
        )
        let throughLink = support.appendingPathComponent("Lamp Bible/Library", isDirectory: true)
        #expect(!LampMeasure.isScratchLibrary(throughLink, fixedHome: top.appendingPathComponent("linked").path,
                                              realHome: real))
        // A library that doesn't exist yet can't be checked: refused.
        let missing = top.appendingPathComponent("home/Library/Application Support/Other/Library")
        #expect(!LampMeasure.isScratchLibrary(missing, fixedHome: home, realHome: real))
    }

    @Test func theDeckItMeasuresHoldsAKitDesignAndPassesTheValidator() throws {
        let deck = LampMeasure.deck()
        let slide = try #require(deck.slides.first)
        #expect(slide.design?.page.map(LampDesignRenderer.isKitPage) == true)
        #expect(slide.design?.settings?["columns"] == .number(3))
        let errors = LampPresentationDeckValidator.validate(deck).filter { $0.severity == .error }
        #expect(errors.isEmpty, "\(errors)")
    }

    private typealias Alternate = (menu: String, title: String, key: String, modifiers: NSEvent.ModifierFlags)

    private static let systemsAlternates: [Alternate] = [
        ("Lamp Bible", "Quit and Keep Windows", "q", [.option, .command]), ("File", "Close All", "w", [.option, .command]),
        ("File", "Close Window", "w", [.shift, .command]),
        ("Window", "Minimize All", "m", [.option, .command]), ("Window", "Zoom All", "", .option),
        ("Window", "Arrange in Front", "", .option),
    ]

    private func addAlternate(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags, to menu: NSMenu) {
        let row = menu.addItem(withTitle: title, action: nil, keyEquivalent: key)
        row.keyEquivalentModifierMask = modifiers
        row.isAlternate = true
    }

    /// The bar the model describes, as far as it is built, as AppKit holds one.
    private func menuBar(
        _ context: LampMenuContext, alternates: [Alternate] = systemsAlternates,
        _ change: (LampMenuItem, NSMenuItem) -> Void = { _, _ in }
    ) -> NSMenu {
        func menu(_ title: String, _ items: [LampMenuItem], isEnabled: Bool = true) -> NSMenu {
            let made = NSMenu(title: title)
            made.autoenablesItems = false
            var heading: String?
            for item in items {
                // A separator goes between two rows, as `sections` puts one.
                if item.kind == .separator, made.items.last.map({ !$0.isSeparatorItem }) == true { made.addItem(.separator()) }
                if item.kind == .heading { heading = item.title }
                guard item.isBuilt else { continue }
                if let title = heading { made.addItem(.sectionHeader(title: title)) }
                heading = nil
                let row = NSMenuItem(title: item.title, action: nil, keyEquivalent: item.shortcut.map { String($0.key) } ?? "")
                row.keyEquivalentModifierMask = item.shortcut.map { shortcut in
                    var mask: NSEvent.ModifierFlags = []
                    if shortcut.modifiers.contains(.control) { mask.insert(.control) }
                    if shortcut.modifiers.contains(.option) { mask.insert(.option) }
                    if shortcut.modifiers.contains(.shift) { mask.insert(.shift) }
                    if shortcut.modifiers.contains(.command) { mask.insert(.command) }
                    return mask
                } ?? []
                row.state = item.state == .on ? .on : .off
                row.isEnabled = item.isEnabled && isEnabled
                if !item.items.isEmpty {
                    row.submenu = menu(item.title, item.items, isEnabled: row.isEnabled)
                    row.isEnabled = true // A submenu's own row always opens.
                }
                change(item, row)
                made.addItem(row)
            }
            return made
        }
        let bar = NSMenu()
        // SwiftUI draws no menu with nothing in it.
        for each in LampMenuBar.menus(context) where each.items.contains(where: \.isBuilt) {
            let row = NSMenuItem(title: each.title, action: nil, keyEquivalent: "")
            let submenu = menu(each.title, each.items)
            for (menu, title, key, modifiers) in alternates where menu == each.title {
                addAlternate(title, key, modifiers, to: submenu)
            }
            row.submenu = submenu
            bar.addItem(row)
        }
        return bar
    }

    private func libraryContext() -> LampMenuContext {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        return context
    }

    private func audit(
        _ bar: NSMenu, owed: LampMeasure.MenusOwed = .init(), unfocused: Set<String> = []
    ) -> LampMeasure.MenuAudit {
        LampMeasure.compareMenus(
            LampMeasure.MenuRow.rows(of: bar), with: LampMenuBar.menus(libraryContext()), owed: owed, unfocused: unfocused
        )
    }

    private func submenu(_ title: String, of bar: NSMenu) throws -> NSMenu {
        try #require(bar.items.first { $0.title == title }?.submenu)
    }

    @Test func theMenuAuditNamesEveryRowThatDiffers() throws {
        let same = audit(menuBar(libraryContext()))
        #expect(same.differences == [])

        let bar = menuBar(libraryContext()) { item, row in
            switch item.id {
            case "file.newTab": row.isEnabled = false
            case "file.newWriting": row.keyEquivalent = "N" // ⇧⌘N, as AppKit may hold it
            case "file.newDeck": row.keyEquivalent = "d"
            case "file.importOrCreate": row.title = "Add…"
            case "edit.find.next": row.state = .mixed
            case "edit.find.previous": row.isEnabled = true
            case "edit.copy": row.isEnabled = false // the system's to say
            case "edit.emoji": row.keyEquivalent = "e"
            case "window.moveAndResize":
                row.submenu = NSMenu(title: row.title)
                row.submenu?.addItem(withTitle: "Left", action: nil, keyEquivalent: "")
            default: break
            }
        }
        try submenu("View", of: bar).addItem(withTitle: "Cross-Reference Markers", action: nil, keyEquivalent: "")
        #expect(audit(bar).differences == [
            "File › New Tab: disabled",
            "File › New Deck: ⌥⇧⌘D, not ⌥⇧⌘N",
            "File › Import or Create Content…: not in the bar",
            "File › Add…: not in the model",
            "Edit › Find › Find Next: mixed, not off",
            "Edit › Find › Find Previous: enabled",
            "View › Cross-Reference Markers: in the bar, and not marked built",
        ])
        // With no key window, a row fed by focus reads disabled or isn't one.
        let unfocused = audit(bar, unfocused: LampMeasure.focusedMenuRows)
        #expect(unfocused.unfocused.sorted() == [
            "Edit › Find › Find Next", "Edit › Find › Find Previous", "Edit › Find › Find and Replace…",
            "Edit › Find › Find…", "File › New Tab",
        ])
        #expect(!unfocused.differences.contains("File › New Tab: disabled"))
        #expect(unfocused.differences.contains("Edit › Find › Find Previous: enabled, with nothing in focus"))
    }

    @Test func theMenuAuditFailsOnARowLeftBehindOrThereTwice() throws {
        let bar = menuBar(libraryContext())
        let view = try submenu("View", of: bar)
        let inspector = view.addItem(withTitle: "Show Inspector", action: nil, keyEquivalent: "i")
        inspector.keyEquivalentModifierMask = [.control, .command]
        let window = try submenu("Window", of: bar)
        for _ in 0..<2 {
            window.addItem(withTitle: "Show Tab Bar", action: nil, keyEquivalent: "[")
                .keyEquivalentModifierMask = [.control, .command]
        }
        try submenu("File", of: bar).addItem(withTitle: "Save", action: nil, keyEquivalent: "")
        window.addItem(withTitle: "Why Jesus Waited", action: #selector(NSWindow.makeKeyAndOrderFront(_:)), keyEquivalent: "")
        let twice = "Window › Show Tab Bar: ⌃⌘[, which Window › Show Tab Bar has"
        #expect(audit(bar).differences == [
            twice,
            "File › Save: in the bar twice",
            "View › Show Inspector: not in the model",
            "Window › Show Tab Bar: not in the model",
            "Window › Show Tab Bar: not in the model",
        ])

        // One of each is owed, each with its chord, and so is a row that isn't there.
        let owed = LampMeasure.MenusOwed(extras: [
            "View › Show Inspector": .init("item 2", .init("i", [.control, .command])),
            "Window › Show Tab Bar": .init("item 2", .init("[", [.shift, .command])),
            "Help › Lamp Bible Help": .init("item 2"),
        ])
        let result = audit(bar, owed: owed)
        #expect(result.extras == ["View › Show Inspector (item 2)", "Window › Show Tab Bar (item 2)"])
        #expect(result.differences == [
            twice,
            "File › Save: in the bar twice",
            "Window › Show Tab Bar: ⌃⌘[, not ⇧⌘[",
            "Window › Show Tab Bar: not in the model",
            "Help › Lamp Bible Help: not in the bar, and still owed to item 2",
        ])
    }

    /// With one tab, holding Shift shows Close Window for Close.
    @Test func theMenuAuditWantsCloseWindowBehindClose() {
        let systems = Self.systemsAlternates.filter { $0.title != "Close Window" }
        #expect(audit(menuBar(libraryContext(), alternates: systems)).differences == [
            "File › Close Window ⇧⌘W: shown nowhere while another key is held",
        ])
        var several = libraryContext()
        several.tabs = .init(kind: .reader, count: 2)
        func differences(_ alternates: [Alternate]) -> [String] {
            LampMeasure.compareMenus(
                LampMeasure.MenuRow.rows(of: menuBar(several, alternates: alternates)), with: LampMenuBar.menus(several)
            ).differences
        }
        #expect(differences(systems) == [])
        #expect(differences(Self.systemsAlternates) == [
            "File › Close Window: ⇧⌘W, which File › Close Window has",
            "File › Close Window: shown while another key is held, with ⇧⌘W",
        ])
    }

    @Test func theMenuAuditHoldsTheOrderAndWhatStandsBetweenRows() throws {
        func moved(_ title: String, in menu: String, to index: (NSMenu) -> Int, _ bar: NSMenu) throws {
            let menu = try submenu(menu, of: bar)
            let row = try #require(menu.items.first { $0.title == title })
            menu.removeItem(row)
            menu.insertItem(row, at: index(menu))
        }
        let swapped = menuBar(libraryContext())
        try moved("New Deck", in: "File", to: { $0.indexOfItem(withTitle: "New Writing") }, swapped)
        #expect(audit(swapped).differences == [
            "File: in the order New Window, New Tab, Duplicate Tab, New Book Reader Window, New Writing Window, "
                + "New Deck, New Writing, New Reading Plan…, Open Writing…, Install Module…, "
                + "Import Personal Study Data…, Import or Create Content…, Save, Recovery Copies…, Close",
        ])
        let owed = LampMeasure.MenusOwed(moves: ["file.newDeck": "item 19"])
        #expect(audit(swapped, owed: owed).differences == [])
        #expect(audit(swapped, owed: owed).layout == ["File › New Deck: out of the model's order (item 19)"])
        #expect(audit(menuBar(libraryContext()), owed: owed).differences == [
            "File › New Deck: out of the model's order (item 19), and it isn't",
        ])

        let run = menuBar(libraryContext())
        let file = try submenu("File", of: run)
        file.removeItem(at: file.indexOfItem(withTitle: "New Writing") - 1)
        file.insertItem(.sectionHeader(title: "Keep"), at: file.indexOfItem(withTitle: "Recovery Copies…"))
        #expect(audit(run).differences == [
            "File › Keep: a heading not in the model",
            "File › New Writing: after no separator, not a separator",
            "File › Recovery Copies…: after “Keep”, not no separator",
        ])
        #expect(audit(run, owed: .init(separators: ["file.newWriting": "item 19"])).layout
            == ["File › New Writing: without the model's separator (item 19)"])
        let separators = LampMeasure.MenusOwed(separators: ["file.newWriting": "item 19", "file.save": "item 20"])
        #expect(audit(run, owed: separators).differences == [
            "File › Keep: a heading not in the model",
            "File › Save: without the model's separator (item 20), and it isn't",
            "File › Recovery Copies…: after “Keep”, not no separator",
        ])
    }

    /// A row the model hasn't got parts the rows either side of it.
    @Test func aSeparatorBelongsToTheRowRightAfterIt() throws {
        let bar = menuBar(libraryContext())
        let file = try submenu("File", of: bar)
        for title in ["New Writing", "Save"] {
            file.insertItem(withTitle: "Before \(title)", action: nil, keyEquivalent: "", at: file.indexOfItem(withTitle: title))
        }
        let owed = LampMeasure.MenusOwed(
            extras: ["File › Before New Writing": .init("item 19"), "File › Before Save": .init("item 20")],
            separators: ["file.save": "item 20"]
        )
        let result = audit(bar, owed: owed)
        #expect(result.differences == ["File › New Writing: after no separator, not a separator"])
        #expect(result.layout == ["File › Save: without the model's separator (item 20)"])
    }

    @Test func theMenuAuditReportsSeparatorsThatPartNothing() throws {
        let bar = menuBar(libraryContext())
        let file = try submenu("File", of: bar)
        file.insertItem(.separator(), at: 0)
        file.insertItem(.separator(), at: file.indexOfItem(withTitle: "Save"))
        file.addItem(.separator())
        // One that is hidden is no fault.
        let hidden = NSMenuItem.separator()
        hidden.isHidden = true
        try submenu("Edit", of: bar).insertItem(hidden, at: 0)
        #expect(audit(bar).differences == [
            "File: a separator before its first row",
            "File › Import or Create Content…: two separators after it",
            "File: a separator after its last row",
        ])
        let owed = LampMeasure.MenusOwed(doubled: ["File › Import or Create Content…": "item 21", "File › New Deck": "item 19"])
        #expect(audit(bar, owed: owed).layout == ["File › Import or Create Content…: two separators after it (item 21)"])
        #expect(audit(bar, owed: owed).differences == [
            "File: a separator before its first row",
            "File: a separator after its last row",
            "File › New Deck: two separators after it (item 19), and there aren't",
        ])
    }

    @Test func theMenuAuditReportsTheFirstRowsHeading() {
        var row = LampMenuItem(id: "a", title: "Today")
        row.isBuilt = true
        let titled = [LampMenu(title: "Go", items: [.init(id: "h", title: "Study", kind: .heading), row])]
        let plain = [LampMenu(title: "Go", items: [row])]
        func live(_ rows: [NSMenuItem]) -> [LampMeasure.MenuRow] {
            let bar = NSMenu()
            let menu = NSMenu(title: "Go")
            rows.forEach(menu.addItem)
            let go = NSMenuItem(title: "Go", action: nil, keyEquivalent: "")
            go.submenu = menu
            bar.addItem(go)
            menu.autoenablesItems = false
            return LampMeasure.MenuRow.rows(of: bar)
        }
        func today() -> NSMenuItem { NSMenuItem(title: "Today", action: nil, keyEquivalent: "") }
        let without = live([today()])
        let with = live([.sectionHeader(title: "Study"), today()])
        #expect(LampMeasure.compareMenus(without, with: titled).differences == ["Go › Today: after no heading, not “Study”"])
        #expect(LampMeasure.compareMenus(with, with: titled).differences == [])
        #expect(LampMeasure.compareMenus(without, with: plain).differences == [])
    }

    @Test func aRowEnabledByAnotherRuleIsOwedAndDisabledWithNothingInFocus() throws {
        let owed = LampMeasure.MenusOwed(enabling: ["file.importStudyData": "item 19"])
        let off = menuBar(libraryContext()) { item, row in
            if item.id == "file.importStudyData" { row.isEnabled = false }
        }
        #expect(audit(off).differences == ["File › Import Personal Study Data…: disabled"])
        #expect(audit(off, owed: owed).differences == [])
        #expect(audit(off, owed: owed).otherRule == ["File › Import Personal Study Data… (item 19)"])
        #expect(audit(menuBar(libraryContext()), owed: owed).differences == [
            "File › Import Personal Study Data…: enabled, with nothing in focus",
        ])
    }

    @Test func whatIsOwedAndNotInTheBarIsReported() {
        let owed = LampMeasure.MenusOwed(
            enabling: ["file.gone": "item 20"], moves: ["file.missing": "item 19"], separators: ["go.none": "item 3"]
        )
        #expect(audit(menuBar(libraryContext()), owed: owed).differences == [
            "file.gone: not in the bar, and still owed to item 20",
            "file.missing: not in the bar, and still owed to item 19",
            "go.none: not in the bar, and still owed to item 3",
        ])
    }

    @Test func theMenuAuditHoldsTheMenusThemselves() throws {
        func title(_ title: String, _ menu: NSMenu? = nil) -> NSMenuItem {
            let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            row.submenu = menu ?? NSMenu(title: title)
            return row
        }
        let bar = menuBar(libraryContext())
        bar.insertItem(title("Passage"), at: bar.indexOfItem(withTitle: "Study"))
        #expect(audit(bar).differences == ["Passage: in the bar, and none of its rows marked built"])

        let more = menuBar(libraryContext())
        more.addItem(title("Help"))
        more.addItem(title("Tools"))
        #expect(audit(more).differences == ["Help: in the bar twice", "Tools: not in the model"])

        let swapped = menuBar(libraryContext())
        let view = try #require(swapped.item(withTitle: "View"))
        swapped.removeItem(view)
        swapped.addItem(view)
        #expect(audit(swapped).differences == ["The menus: in the order Lamp Bible, File, Edit, Go, Study, Window, Help, View"])
    }

    @Test func aHiddenRowThatTakesAKeyIsReported() throws {
        let bar = menuBar(libraryContext())
        func hide(_ title: String, _ key: String, in menu: String, takesKey: Bool) throws {
            let row = try submenu(menu, of: bar).addItem(withTitle: title, action: nil, keyEquivalent: key)
            row.keyEquivalentModifierMask = [.option, .command]
            row.isHidden = true
            row.allowsKeyEquivalentWhenHidden = takesKey
        }
        try hide("Toggle Sidebar", "s", in: "Help", takesKey: true)
        try hide("Toggle Inspector", "i", in: "Help", takesKey: false)
        // The system's other key for a row of its own, and one it hasn't got.
        try hide("Emoji & Symbols", " ", in: "Edit", takesKey: true)
        try submenu("Edit", of: bar).items.last?.keyEquivalentModifierMask = [.control, .command]
        try hide("Emoji & Symbols", "e", in: "Edit", takesKey: true)
        #expect(audit(bar).differences == [
            "Edit › Emoji & Symbols: hidden, and takes ⌥⌘E", "Help › Toggle Sidebar: hidden, and takes ⌥⌘S",
        ])

        let rows = try submenu("Help", of: bar).items.map { LampMeasure.MenuRow($0).fields }
        #expect(rows.map { $0["hidden"] as? Bool } == [false, false, true, true])
        #expect(rows.map { $0["takes key"] as? Bool } == [true, true, true, false])
        #expect(LampMeasure.MenuRow(.separator()).fields["hidden"] as? Bool == false)
    }

    @Test func anAlternateRowTheSystemHasNotGotIsReported() throws {
        let bar = menuBar(libraryContext())
        #expect(audit(bar).differences == [])
        let file = try submenu("File", of: bar)
        addAlternate("Close All", "x", [.option, .command], to: file)
        addAlternate("New Presenter Window", "", .option, to: file)
        #expect(audit(bar).differences == [
            "File › Close All: shown while another key is held, with ⌥⌘X",
            "File › New Presenter Window: shown while another key is held, with no key",
        ])
    }

    /// Quit's alternate is named by whichever Quit itself doesn't do.
    @Test func eachOfTheSystemsAlternateRowsIsThereOnceByEitherName() throws {
        var alternates = Self.systemsAlternates
        alternates[0].title = "Quit and Close All Windows"
        #expect(audit(menuBar(libraryContext(), alternates: alternates)).differences == [])
        alternates.append(Self.systemsAlternates[0])
        alternates.removeAll { $0.title == "Zoom All" }
        #expect(audit(menuBar(libraryContext(), alternates: alternates)).differences == [
            "Lamp Bible › Quit and Keep Windows: ⌥⌘Q, which Lamp Bible › Quit and Close All Windows has",
            "Lamp Bible › Quit and Close All Windows ⌥⌘Q or Lamp Bible › Quit and Keep Windows ⌥⌘Q: "
                + "shown 2 times while another key is held",
            "Window › Zoom All: shown nowhere while another key is held",
        ])
    }

    @Test func anOwedRowIsHeldToItsEnabledState() throws {
        let bar = menuBar(libraryContext())
        try submenu("View", of: bar).addItem(withTitle: "Show Inspector", action: nil, keyEquivalent: "").isEnabled = false
        func owed(_ isEnabled: Bool) -> LampMeasure.MenusOwed {
            .init(extras: ["View › Show Inspector": .init("item 2", isEnabled: isEnabled)])
        }
        #expect(audit(bar, owed: owed(false)).differences == [])
        #expect(audit(bar, owed: owed(true)).differences == ["View › Show Inspector: disabled"])
    }

    @Test func theMenuBarsEndIsARangeWithNoGapAfterTheLastTitle() {
        #expect(LampMeasure.menuBarEnd([50, 30, 20]) == 183...203)
    }

    @Test func theScriptLaunchesEveryMeasureTheAppHasAndNoOther() throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/measure.py")
        let text = try String(contentsOf: script, encoding: .utf8)
        let block = try #require(text.range(of: "MEASURES = [").map { text[$0.upperBound...] })
        let list = block[..<(block.range(of: "\n]")?.lowerBound ?? block.endIndex)]
        let named = list.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: "\"")
            return parts.count >= 2 ? String(parts[1]) : nil
        }
        let names = LampMeasure.measures.map(\.name) + LampMeasure.writingMeasures.map(\.name)
            + LampMeasure.browseMeasures.map(\.name) + LampMeasure.openMeasures + [LampMeasure.menusMeasure]
        #expect(Set(names).count == names.count)
        // In the script's own order, which runs those that write into the
        // clone after those that must find it as it was.
        #expect(named.sorted() == names.sorted())
    }
}
#endif
