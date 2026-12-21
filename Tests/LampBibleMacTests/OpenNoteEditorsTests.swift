import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct OpenNoteEditorsTests {
    @Test func theHoldFollowsTheEditorAndEndsWithIt() {
        let temporary = TemporaryDefaults("lamp.note-editor.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let defaults = temporary.defaults
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: defaults,
                                 agentApplicationSupportURL: nil)
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        let reader = ReaderWorkspace()
        let link = ReaderScrollLink(defaults: defaults)
        let reload = UUID()
        var disappearances = 0
        func editor(_ verse: Int) -> AnyView {
            AnyView(PersonalNoteEditor(
                reference: verse, verse: nil, target: NoteTarget("study", in: model),
                editableNotes: [], hasPersonalNote: false, installedNotes: [], reloadToken: reload
            ).environmentObject(model).environmentObject(reader).environmentObject(link)
                .onDisappear { disappearances += 1 }
                .environment(pane).defaultAppStorage(defaults))
        }
        let first = 43_003_016, next = first + 1
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 420, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: editor(first))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        #expect(!window.isKeyWindow)
        #expect(OpenNoteEditors.verses.contains(first))

        // ReaderTabHosts hides the hosting view of a kept tab.
        host.isHidden = true
        host.layoutSubtreeIfNeeded()
        #expect(disappearances == 0)
        #expect(OpenNoteEditors.verses.contains(first))
        host.isHidden = false

        host.rootView = editor(next)
        host.layoutSubtreeIfNeeded()
        #expect(!OpenNoteEditors.verses.contains(first))
        #expect(OpenNoteEditors.verses.contains(next))

        host.rootView = AnyView(EmptyView())
        host.layoutSubtreeIfNeeded()
        #expect(disappearances == 1)
        #expect(!OpenNoteEditors.verses.contains(next))
    }

    @Test func closingOneEditorLeavesTheOtherOnTheSameVerse() {
        let verse = 43_003_018
        var editors = [OpenNoteEditors.Hold(verse), OpenNoteEditors.Hold(verse)]
        editors.removeFirst()
        #expect(OpenNoteEditors.verses.contains(verse))
        editors.removeAll()
        #expect(!OpenNoteEditors.verses.contains(verse))
    }

    @Test func closingDuringACopyKeepsItsVerseUntilTheWorkEnds() async throws {
        let verse = 43_003_019
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root)
        let source = root.appendingPathComponent("sun.png")
        let bytes = Data("sunrise".utf8)
        try bytes.write(to: source)
        let destination = NoteMediaDestination(reference: verse, moduleID: LampPersonalModule.notes.id)
        var editor: OpenNoteEditors.Hold? = OpenNoteEditors.Hold(verse)
        let work = OpenNoteEditors.Hold(verse).run {
            async let picture = destination.store(source, in: library)
            #expect(editor != nil)
            editor = nil
            do {
                let stored = try await picture
                #expect(try Data(contentsOf: stored) == bytes)
            } catch {
                Issue.record(error)
            }
            #expect(OpenNoteEditors.verses.contains(verse))
        }
        await work.value
        #expect(!OpenNoteEditors.verses.contains(verse))
    }
}
