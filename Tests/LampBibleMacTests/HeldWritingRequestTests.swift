import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// A writing asked for before the writings are read waits for them, and
/// opens then unless something else was chosen meanwhile.
@MainActor @Suite(.serialized)
struct HeldWritingRequestTests {
    private struct ReadFailed: Error {}

    /// Writing's pane, off-screen, over a library whose writings the test
    /// reads when it chooses to, with a text view for each editor.
    @MainActor
    private final class Pane {
        let model: LibraryModel
        let asked: WritingDestination
        var requested: WritingDestination?
        /// The writing of each editor mounted, nil for a draft.
        var mounted: [String?] = []
        var stage: WritingPaneOpening.Stage?
        var selection: Binding<String?> = .constant(nil)
        let window: NSWindow
        private let root: URL
        private let temporary = TemporaryDefaults("lamp.heldRequest.")

        /// - Parameter startsDraft: starts a new writing as soon as the pane
        ///   has first opened, with the request held.
        init(startsDraft: Bool, module: String?) {
            asked = WritingDestination(id: LampExactID("asked"), module: module.map { LampExactID($0) })
            var startsDraft = startsDraft
            root = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)")
            model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
            requested = asked
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let view = DevotionalsView(
                requestedWriting: Binding(get: { self.requested }, set: { self.requested = $0 }),
                requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: WritingPlaces(),
                paneProbe: .init(editor: { request in
                    AnyView(MarkdownTextEditor(text: .constant("Opening words"),
                                               selection: .constant(NSRange(location: 0, length: 0)))
                        .onAppear { self.mounted.append(request.devotionalID) })
                }, committed: { _, _ in }, choiceTime: .now - .seconds(1), commands: { frame, _, new, selection, _ in
                    self.stage = frame.stage
                    self.selection = selection
                    if startsDraft, frame.stage == .editor {
                        startsDraft = false
                        #expect(self.requested == self.asked && self.mounted.isEmpty)
                        new()
                    }
                })
            ).environmentObject(model).defaultAppStorage(temporary.defaults)
            window.contentView = NSHostingView(rootView: view.transaction { $0.disablesAnimations = true })
            window.showOffScreen()
        }

        func close() {
            window.contentView = nil
            window.close()
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }

        /// Lets every frame the pane has asked for commit: more turns than
        /// the longest opening takes.
        func settle() async {
            for _ in 0..<20 {
                window.contentView?.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in
                    onNextIdle { _ in continuation.resume() }
                }
            }
        }

        func writing(_ id: String) -> LampDevotional {
            LampDevotional(id: id, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                           title: id, content: "Opening words", isEditable: true)
        }

        func read(_ ids: String...) async throws {
            let writings = ids.map(writing)
            try await model.writings.read(quiet: false) { writings }
            await settle()
        }

        func save(_ id: String) async throws {
            _ = try await model.savePersonalDevotional(writing(id))
            await settle()
        }

        var editor: NSTextView? {
            func find(_ view: NSView?) -> NSTextView? {
                (view as? NSTextView) ?? view?.subviews.lazy.compactMap { find($0) }.first
            }
            return find(window.contentView)
        }
    }

    private func withPane(startsDraft: Bool = false, module: String? = nil, _ body: (Pane) async throws -> Void) async throws {
        let pane = Pane(startsDraft: startsDraft, module: module)
        defer { pane.close() }
        await pane.settle()
        try #require(pane.stage == .editor && pane.mounted == (startsDraft ? [nil] : []))
        if !startsDraft { try #require(pane.requested == pane.asked) }
        try await body(pane)
    }

    @Test(arguments: [false, true])
    func aDraftKeepsThePaneAndItsKeyboardWhenTheReadLands(savedFirst: Bool) async throws {
        try await withPane(startsDraft: true) { pane in
            let editor = try #require(pane.editor)
            try #require(pane.window.makeFirstResponder(editor))
            if savedFirst {
                try await pane.save("draft")
                try #require(pane.model.writings.readState == .reading)
                #expect(pane.mounted == [nil])
                #expect(pane.window.firstResponder === editor)
            }
            try await pane.read("asked", "draft")
            #expect(pane.requested == nil)
            #expect(pane.mounted == [nil])
            #expect(pane.stage == .editor)
            #expect(pane.window.firstResponder === editor)
        }
    }

    @Test func aWritingChosenFromTheListKeepsThePaneWhenTheReadLands() async throws {
        try await withPane { pane in
            try await pane.save("another")
            pane.selection.wrappedValue = "another"
            await pane.settle()
            try #require(pane.mounted == ["another"])
            let editor = try #require(pane.editor)
            try #require(pane.window.makeFirstResponder(editor))
            try await pane.read("another", "asked")
            #expect(pane.requested == nil)
            #expect(pane.mounted == ["another"])
            #expect(pane.window.firstResponder === editor)
        }
    }

    @Test(arguments: [false, true])
    func aHeldRequestOpensOnceItsWritingIsRead(emptyFirst: Bool) async throws {
        try await withPane { pane in
            if emptyFirst {
                try await pane.read()
                try #require(pane.model.writings.readState == .ready)
                #expect(pane.requested == nil)
                #expect(pane.mounted.isEmpty)
            }
            try await pane.read("another", "asked")
            #expect(pane.requested == nil)
            #expect(pane.mounted == ["asked"])
        }
    }

    /// Another window's save lists its writing before the read lands.
    @Test func aHeldRequestOutlastsAnotherWritingsSaveAndAFailedRead() async throws {
        try await withPane { pane in
            try await pane.save("another")
            #expect(pane.requested == pane.asked)
            #expect(pane.mounted.isEmpty)
            await #expect(throws: ReadFailed.self) {
                try await pane.model.writings.read(quiet: false) { throw ReadFailed() }
            }
            await pane.settle()
            try #require(pane.model.writings.readState == .failed)
            #expect(pane.requested == pane.asked)
            #expect(pane.mounted.isEmpty)
            try await pane.read("another", "asked")
            #expect(pane.requested == nil)
            #expect(pane.mounted == ["asked"])
        }
    }

    /// The writer's own with the same id is saved, in another window, before
    /// the installed one asked for has been read.
    @Test func aRequestWaitsForItsOwnModulesCopy() async throws {
        try await withPane(module: "installed") { pane in
            try await pane.save("asked")
            try #require(pane.model.writings.readState == .reading)
            #expect(pane.requested == pane.asked)
            #expect(pane.mounted.isEmpty)
            let installed = LampDevotional(id: "asked", moduleID: "installed", moduleName: "Installed",
                                           title: "asked", content: "Another's words", isEditable: false)
            let own = pane.writing("asked")
            try await pane.model.writings.read(quiet: false) { [own, installed] }
            await pane.settle()
            #expect(pane.requested == nil)
            // Read and not edited: it isn't the writer's.
            #expect(pane.mounted.isEmpty)
        }
    }

    @Test func aRequestIsTakenOnceItsOwnWritingIsListed() async throws {
        try await withPane { pane in
            try await pane.save("asked")
            try #require(pane.model.writings.readState == .reading)
            #expect(pane.requested == nil)
            #expect(pane.mounted == ["asked"])
        }
    }
}
