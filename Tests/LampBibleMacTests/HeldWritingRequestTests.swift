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
        /// How the pane's window left Writing.
        let places = WritingPlaces()
        /// The writing of each editor mounted, nil for a draft.
        var mounted: [String?] = []
        var stage: WritingPaneOpening.Stage?
        var selection: Binding<String?> = .constant(nil)
        let window: NSWindow
        private let root: URL
        private let temporary = TemporaryDefaults("lamp.heldRequest.")

        /// - Parameter startsDraft: starts a new writing as soon as the pane
        ///   has first opened, with the request held.
        /// - Parameter start: an agent's request to start the writing asked
        ///   for, waiting as the pane opens, with AI features on.
        init(startsDraft: Bool, module: String?, start: LampWritingStarts.Start? = nil) throws {
            // A link's, where the writing waits to be made.
            asked = WritingDestination(id: LampExactID("asked"), module: module.map { LampExactID($0) },
                                       waitToken: start == nil ? nil : UUID())
            var startsDraft = startsDraft
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)")
            self.root = root
            let support = start == nil ? nil : root.appendingPathComponent("Support", isDirectory: true)
            if start != nil { temporary.defaults.set(true, forKey: LampPreferenceDefaults.aiFeaturesKey) }
            model = LibraryModel(library: LampLibrary(rootURL: root.appendingPathComponent("Library")),
                                 defaults: temporary.defaults, agentApplicationSupportURL: support)
            // Its take-ins are the test's: not one another test's activation
            // runs when it likes.
            model.takesInWhenLampComesForward = false
            if let start, let support {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                try LampWritingStarts.write(start, inApplicationSupport: support)
            }
            requested = asked
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let view = DevotionalsView(
                requestedWriting: Binding(get: { self.requested }, set: { self.requested = $0 }),
                requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: places,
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

        /// Writing left for another section: the pane goes.
        func leave() async {
            window.contentView = nil
            await settle()
        }

        var inWriting: Bool { window.contentView != nil }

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

        var request: Binding<WritingDestination?> {
            Binding(get: { self.requested }, set: { self.requested = $0 })
        }

        /// Settles until `done`, for a change the pane draws once it is
        /// next updated, which can take more turns under a busy test run;
        /// at most ten settles.
        func settle(until done: () -> Bool) async {
            for _ in 0..<10 where !done() { await settle() }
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

    private func withPane(
        startsDraft: Bool = false, module: String? = nil, start: LampWritingStarts.Start? = nil,
        _ body: (Pane) async throws -> Void
    ) async throws {
        let pane = try Pane(startsDraft: startsDraft, module: module, start: start)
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

    /// An agent's request to start the writing asked for: one Lamp can make
    /// now, or a reader chat's whose reply is never on disk after it, which
    /// a take-in leaves waiting.
    private func start(madeNow: Bool) -> LampWritingStarts.Start {
        madeNow ? .init(id: "asked", title: "asked")
            : .init(id: "asked", title: "asked", readerChatID: UUID(), readerChatProviderID: "claude",
                    askedAt: .distantFuture)
    }

    /// A link to a writing an agent asked to start, followed before Lamp
    /// has made it: Writing holds the request, past the read of the
    /// writings, until the take-in the link began has run. Then it opens
    /// the writing if it was made and nothing has taken the request's
    /// place, a writing chosen or a new draft begun; and withdraws it if
    /// the writing wasn't made.
    @Test(arguments: ["made", "another chosen meanwhile", "a draft begun meanwhile", "never made"])
    func aLinkToAWritingWaitingToStartIsHeldUntilItIsMade(_ row: String) async throws {
        try await withPane(startsDraft: row == "a draft begun meanwhile", start: start(madeNow: row != "never made")) { pane in
            try await pane.read("another")
            try #require(pane.model.writings.readState == .ready)
            if row == "a draft begun meanwhile" {
                #expect(pane.requested == nil)
            } else {
                #expect(pane.requested == pane.asked, "held while it waits to be made")
                #expect(pane.mounted.isEmpty)
            }
            if row == "another chosen meanwhile" {
                pane.selection.wrappedValue = "another"
                await pane.settle()
                try #require(pane.mounted == ["another"])
            }

            await pane.asked.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })
            await pane.settle(until: { pane.requested == nil && (row != "made" || pane.mounted.contains("asked")) })

            #expect(pane.requested == nil)
            #expect((pane.model.title(ofWriting: "asked") != nil) == (row != "never made"))
            switch row {
            case "made": #expect(pane.mounted == ["asked"])
            case "another chosen meanwhile": #expect(pane.mounted == ["another"])
            case "a draft begun meanwhile": #expect(pane.mounted == [nil])
            default: #expect(pane.mounted.isEmpty)
            }
        }
    }

    /// The same link followed from a writing open in the pane, its caret
    /// in the text: the writing stays, with the keyboard, while the one
    /// asked for is made. Once made, the link moves the pane to it, as any
    /// writing link does, and doesn't give it the keyboard; never made, the
    /// writing open stays, keyboard and all.
    @Test(arguments: [true, false])
    func aLinkFollowedFromAnOpenWritingMovesThePaneOnlyOnceItsWritingIsMade(made: Bool) async throws {
        try await withPane(start: start(madeNow: made)) { pane in
            try await pane.read("open")
            pane.selection.wrappedValue = "open"
            await pane.settle()
            try #require(pane.mounted == ["open"] && pane.requested == nil)
            let open = try #require(pane.editor)
            try #require(pane.window.makeFirstResponder(open))

            pane.requested = pane.asked
            await pane.settle()
            #expect(pane.mounted == ["open"], "held")
            #expect(pane.window.firstResponder === open)

            await pane.asked.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })
            await pane.settle(until: { pane.requested == nil && (!made || pane.mounted.contains("asked")) })

            #expect((pane.model.title(ofWriting: "asked") != nil) == made)
            #expect(pane.model.errorMessage == nil)
            #expect(pane.requested == nil)
            if made {
                #expect(pane.mounted == ["open", "asked"])
                let asked = try #require(pane.editor)
                #expect(asked !== open)
                #expect(pane.window.firstResponder !== asked)
            } else {
                #expect(pane.mounted == ["open"])
                #expect(pane.window.firstResponder === open)
            }
        }
    }

    /// Writing left while the link waits, from a writing shown there: that
    /// writing is what Writing comes back to, not the one the link asked
    /// for. Left with none shown: the link lets go once the take-in has
    /// run, made or not, so Writing doesn't jump to it when next shown.
    @Test(arguments: [true, false])
    func leavingWritingWhileALinkWaitsKeepsWhatWasShown(showingOne: Bool) async throws {
        try await withPane(start: start(madeNow: true)) { pane in
            try await pane.read("open")
            if showingOne {
                pane.selection.wrappedValue = "open"
                await pane.settle()
                try #require(pane.mounted == ["open"] && pane.requested == nil)
                pane.requested = pane.asked
                await pane.settle()
            }
            try #require(pane.requested == pane.asked, "held")

            await pane.leave()
            await pane.asked.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })

            #expect(pane.model.title(ofWriting: "asked") != nil, "made")
            #expect(pane.requested == nil, "the link let go")
            #expect(pane.places.left?.id == (showingOne ? LampExactID("open") : nil))
        }
    }

    /// A link to a writing the library holds that the list doesn't have
    /// yet (the read after launch still under way), with a start for it
    /// left behind that this take-in doesn't make: the library is asked,
    /// and the link opens it rather than letting go of it as never made.
    @Test func aLinkToAWritingTheLibraryHoldsButTheListLacksOpensIt() async throws {
        try await withPane(start: start(madeNow: false)) { pane in
            try await pane.read("another")
            _ = try await pane.model.library.savePersonalDevotional(pane.writing("asked"))
            try #require(pane.model.title(ofWriting: "asked") == nil, "held, not listed")
            try #require(pane.requested == pane.asked)

            await pane.asked.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })
            await pane.settle(until: { pane.requested == nil && pane.mounted.contains("asked") })

            #expect(pane.requested == nil)
            #expect(pane.mounted == ["asked"])
        }
    }

    /// The same waiting link clicked again while the first click's wait
    /// runs: the first, finding the writing still not made, lets go of
    /// its own request only, and the second click's stays held.
    @Test func aWaitingLinkClickedAgainKeepsTheSecondClicksHold() async throws {
        try await withPane(start: start(madeNow: false)) { pane in
            try await pane.read("another")
            let first = pane.asked
            let second = WritingDestination(id: first.id, module: first.module, waitToken: UUID())
            pane.requested = second
            await pane.settle()

            await first.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })
            #expect(pane.requested == second, "the second click's, still held")

            await second.holdUntilMade(in: pane.request, model: pane.model, stillInWriting: { pane.inWriting })
            #expect(pane.requested == nil, "let go by its own wait")
        }
    }
}
