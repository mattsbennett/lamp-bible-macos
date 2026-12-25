import AppKit
@testable import LampBibleMacSupport
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampCore

/// What Slide Studio opens for the deck or writing a window is asked for.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SlideStudioOpeningTests {
    private static let id = "3583373a-51c0-4e0b-9c1d-6b1f0e2a7d44"

    /// A deck this Lamp can't read, as a later one's.
    private static func later(_ id: String, _ title: String = "Easter", writing: String? = nil) -> Data {
        let source = writing.map { #""source":{"kind":"writing","id":"\#($0)"},"# } ?? ""
        return Data(#"{"id":"\#(id)","title":"\#(title)",\#(source)"slides":[{"id":"s","layout":"unheardOf"}]}"#.utf8)
    }

    private func library() throws -> LampPresentationDeckStore {
        let store = LampPresentationDeckStore(
            rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("lamp-opening-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: store.decksDirectoryURL, withIntermediateDirectories: true)
        return store
    }

    private func files(in store: LampPresentationDeckStore) throws -> [String: Data] {
        try FileManager.default.contentsOfDirectory(atPath: store.decksDirectoryURL.path).reduce(into: [:]) {
            $0[$1] = try Data(contentsOf: store.decksDirectoryURL.appendingPathComponent($1))
        }
    }

    private static func open(
        deck id: String?, orWriting writing: String?, new: LampPresentationDeck, in store: LampPresentationDeckStore,
        pastDraft: Bool = false, beforeMaking: () throws -> Void = {}
    ) throws -> (found: LampSlideStudioOpening, decks: [LampPresentationDeck], draft: LampPresentationDeck?) {
        try LampSlideStudioOpening.open(
            deck: id, orWriting: writing, new: new, in: store, drafts: drafts(of: store), pastDraft: pastDraft,
            beforeMaking: beforeMaking)
    }

    private static func drafts(of store: LampPresentationDeckStore) -> URL {
        store.rootURL.appendingPathComponent("Support", isDirectory: true)
    }

    private static func new(_ id: String = id) -> LampPresentationDeck {
        var deck = LampPresentationDeck.starter()
        deck.id = id
        return deck
    }

    private static let unreadable = " can’t be opened. Its file may be damaged, or from a later version of Lamp. It was left as it is."

    /// The blank one was the later save, and went over the real one on every
    /// other device.
    @Test func aBlankDeckNeverGoesOverOneLampCannotRead() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let store = LampPresentationDeckStore(rootURL: h.root), real = Self.later(Self.id)
        try FileManager.default.createDirectory(at: store.decksDirectoryURL, withIntermediateDirectories: true)
        try real.write(to: store.deckFileURL(for: Self.id))
        try #require(await h.controller.sync(library: h.library))
        let path = "Workspaces/Presentations/\(Self.id).lampdeck"
        try #require(h.server.data(at: path) == real)

        let found = try Self.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store).found
        #expect(found == .nothing("“Easter”" + Self.unreadable))
        #expect(await h.controller.sync(library: h.library))
        #expect(h.server.data(at: path) == real)
        #expect(try files(in: store) == ["\(Self.id).lampdeck": real])
    }

    /// Whatever has the deck's own name stays, and is what the window says.
    @Test func aFileWithTheDecksNameIsLeftAlone() throws {
        let store = try library()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let file = store.deckFileURL(for: Self.id)
        for (bytes, said) in [
            (Data(#"{"id":"35833"#.utf8), "This presentation" + Self.unreadable),
            (Self.later(Self.id, " "), "This presentation" + Self.unreadable),
            (Self.later("another", "Advent"),
             "Lamp would keep this presentation in the same file as “Advent”, so it can’t be opened here."),
        ] {
            try bytes.write(to: file)
            #expect(try Self.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store).found == .nothing(said))
            #expect(try files(in: store) == [file.lastPathComponent: bytes])
        }
        // One put there between the look and the save, too.
        try FileManager.default.removeItem(at: file)
        let real = Self.later(Self.id)
        let raced = try Self.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store) {
            try real.write(to: file)
        }
        #expect(raced.found == .nothing("“Easter”" + Self.unreadable))
        #expect(try files(in: store) == [file.lastPathComponent: real])
    }

    /// A deck asked for that isn't here is not made: it may be on its way
    /// from another device. Nor is one that was deleted. Only a new deck's
    /// window makes one, once.
    @Test func aDeckIsMadeOnlyForANewOne() throws {
        let store = try library()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        let new = Self.new()
        #expect(try Self.open(deck: "elsewhere", orWriting: nil, new: new, in: store).found == .nothing(
            "This presentation isn’t in your library. If it’s on another device, it opens here once it has synced."))
        #expect(try files(in: store).isEmpty)
        let made = try Self.open(deck: new.id, orWriting: nil, new: new, in: store)
        #expect(made.found == .opens(new) && made.decks == [new])
        #expect(try store.deck(id: new.id) == new)
        #expect(try Self.open(deck: new.id, orWriting: nil, new: Self.new(), in: store).found == .opens(new))
        try store.deleteEverywhere(id: new.id)
        #expect(try Self.open(deck: new.id, orWriting: nil, new: new, in: store).found
            == .nothing("This presentation was deleted."))
        #expect(try store.decks() == [])
    }

    /// Nor is a blank one made for a writing whose own can't be read.
    @Test func aWritingsUnreadableDeckIsNotGivenABlankTwin() throws {
        let store = try library()
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        var new = Self.new()
        new.source = .init(kind: .writing, id: "advent")
        try Self.later("other", "Other", writing: "lent").write(to: store.deckFileURL(for: "other"))
        try Self.later("real", "Easter", writing: "advent").write(to: store.deckFileURL(for: "real"))
        #expect(try Self.open(deck: nil, orWriting: "advent", new: new, in: store).found
            == .nothing("“Easter”" + Self.unreadable))
        #expect(try files(in: store).count == 2)
        try FileManager.default.removeItem(at: store.deckFileURL(for: "real"))
        #expect(try Self.open(deck: nil, orWriting: "advent", new: new, in: store).found == .opens(new))
        #expect(try Self.open(deck: nil, orWriting: "advent", new: Self.new("x"), in: store).found == .opens(new))
    }

    /// Unfinished changes to a deck that can't be shown are kept where only
    /// that deck would have found them.
    @Test func aDraftOfADeckThatCannotBeOpenedIsOffered() throws {
        let store = try library(), drafts = Self.drafts(of: store)
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        var mine = Self.new("lost"), other = Self.new("other")
        mine.source = .init(kind: .writing, id: "advent")
        other.source = .init(kind: .writing, id: "lent")
        for draft in [mine, other] { try LampSlideStudioDrafts.write(draft, inApplicationSupport: drafts) }
        var new = Self.new()
        new.source = mine.source
        func ask(_ id: String?, _ writing: String?, past: Bool = false) throws -> (LampSlideStudioOpening, LampPresentationDeck?) {
            let answer = try Self.open(deck: id, orWriting: writing, new: new, in: store, pastDraft: past)
            return (answer.found, answer.draft)
        }
        // Not here, unreadable, then deleted.
        #expect(try ask("lost", nil).1 == mine)
        #expect(try ask("elsewhere", nil).1 == nil)
        #expect(try ask(nil, "advent") == (.nothing("The presentation for this writing isn’t in your library."), mine))
        #expect(try files(in: store).isEmpty)
        let url = store.deckFileURL(for: "lost")
        try Self.later("lost", writing: "advent").write(to: url)
        #expect(try ask("lost", nil) == (.nothing("“Easter”" + Self.unreadable), mine))
        #expect(try ask(nil, "advent") == (.nothing("“Easter”" + Self.unreadable), mine))
        try store.deleteEverywhere(id: "lost")
        #expect(try ask("lost", nil) == (.nothing("This presentation was deleted."), mine))
        // A blank one all the same, where that is chosen; then the writing
        // has a presentation, and opens it.
        #expect(try ask(nil, "advent", past: true) == (.opens(new), nil))
        #expect(try ask(nil, "advent") == (.opens(new), nil))
        // One whose deck is listed is found by that deck, though it names
        // the writing the deck has left.
        var moved = Self.new("moved")
        try store.save(moved)
        moved.source = .init(kind: .writing, id: "psalm")
        try LampSlideStudioDrafts.write(moved, inApplicationSupport: drafts)
        new = Self.new("another")
        new.source = moved.source
        #expect(try ask(nil, "psalm") == (.opens(new), nil))
    }

    /// Its draft is let go only once the new deck is in the library. Until
    /// then what is typed goes back where it would be found.
    @Test func aDraftOpenedAsANewDeckIsKeptUntilThatIsStored() throws {
        let store = try library(), drafts = Self.drafts(of: store)
        defer { try? FileManager.default.removeItem(at: store.rootURL) }
        var draft = Self.new("lost")
        draft.title = ""
        try LampSlideStudioDrafts.write(draft, inApplicationSupport: drafts)
        var new = draft, base: LampPresentationDeck?
        new.id = LampSlideStudioOpening.freshID()
        new.slides[0].blocks[0].text = "Typed since"
        func save() throws -> LampSlideStudioSaving.Outcome {
            try LampSlideStudioSaving.save(new, madeFrom: &base, fromDraftOf: "lost", in: store, inApplicationSupport: drafts)
        }
        #expect(try save() == .unfinished)
        draft.slides = new.slides
        #expect(LampSlideStudioDrafts.read(forDeck: "lost", inApplicationSupport: drafts) == draft)
        #expect(LampSlideStudioDrafts.read(forDeck: new.id, inApplicationSupport: drafts) == nil)
        new.title = "Found"
        #expect(try save() == .stored(new, notice: nil))
        #expect(try store.decks() == [new])
        #expect(LampSlideStudioDrafts.read(forDeck: "lost", inApplicationSupport: drafts) == nil)
    }

    /// The window itself, off-screen: nothing to edit or save over a deck it
    /// can't read, and the deck opens once it can be.
    @Test func aWindowHoldsNothingUntilItsDeckCanBeRead() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let store = LampPresentationDeckStore(rootURL: h.root), real = Self.later(Self.id), inbox = SlideStudioInbox.shared
        // Listed once the window has looked.
        let other = Self.new("other-\(UUID().uuidString)")
        try store.save(other)
        try real.write(to: store.deckFileURL(for: Self.id))
        let model = LibraryModel(
            library: h.library, defaults: h.defaults, agentApplicationSupportURL: h.root.appendingPathComponent("Support"))
        let window = studio(.init(newDeckID: Self.id), model, h)
        defer { window.close() }
        func until(_ done: () -> Bool) async throws { try await Self.until(in: window, done) }
        try await until { inbox.decks.contains { $0.id == other.id } }
        #expect(!inbox.isShowing(Self.id) && !inbox.isShowing(other.id))
        #expect(try Data(contentsOf: store.deckFileURL(for: Self.id)) == real)
        var readable = Self.new()
        readable.title = "Easter"
        try store.save(readable)
        try await until { inbox.isShowing(Self.id) }
        #expect(try store.deck(id: Self.id) == readable)
        window.contentView = nil
        try await until { !inbox.isShowing(Self.id) }
    }

    private func studio(_ request: SlideStudioRequest, _ model: LibraryModel, _ h: SyncHarness) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SlideStudioView(request: request)
            .environmentObject(model).environmentObject(LampPresentationRemoteHost()).defaultAppStorage(h.defaults))
        window.showOffScreen()
        return window
    }

    private static func until(in window: NSWindow, _ done: () -> Bool) async throws {
        while !done() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The button, in the window: the draft goes into the library under an
    /// ID of its own, and the file that can't be read stays.
    @Test func theWindowOpensADraftAsANewPresentation() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let store = LampPresentationDeckStore(rootURL: h.root), real = Self.later(Self.id)
        let support = h.root.appendingPathComponent("Support")
        try FileManager.default.createDirectory(at: store.decksDirectoryURL, withIntermediateDirectories: true)
        try real.write(to: store.deckFileURL(for: Self.id))
        var draft = Self.new()
        draft.title = "Unfinished \(UUID().uuidString)"
        try LampSlideStudioDrafts.write(draft, inApplicationSupport: support)
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: support)
        let window = studio(.init(deckID: Self.id), model, h), second = studio(.init(deckID: Self.id), model, h)
        defer { [window, second].forEach { $0.close() } }
        func button(_ name: String, in window: NSWindow) -> SpokenElement? {
            SpokenElement.all(in: window.contentView).first { $0.name == name }
        }
        let open = "Open as a New Presentation"
        try await withAssistiveReading {
            for window in [window, second] { try await Self.until(in: window) { button(open, in: window) != nil } }
            #expect(button("Start a Blank Presentation", in: window) == nil)
            button(open, in: window)?.press()
            try await Self.until(in: window) { ((try? store.decks()) ?? []).contains { $0.title == draft.title } }
            // The other window still offers it, and looks again.
            button(open, in: second)?.press()
            try await Self.until(in: second) { button(open, in: second) == nil }
            #expect(button("Can’t Open Presentation", in: second) != nil)
        }
        try #require(try store.decks().filter { $0.title == draft.title }.count == 1)
        let saved = try #require(try store.decks().first { $0.title == draft.title })
        draft.id = saved.id
        #expect(saved == draft && saved.id != Self.id)
        #expect(SlideStudioInbox.shared.isShowing(saved.id))
        #expect(LampSlideStudioDrafts.read(forDeck: Self.id, inApplicationSupport: support) == nil)
        #expect(try Data(contentsOf: store.deckFileURL(for: Self.id)) == real)
    }

    /// What an import was copying as Lamp was stopped goes at launch.
    @Test func aLaunchClearsAwayAStoppedImport() throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let left = h.root.appendingPathComponent(".lamp-sync-staging/delivery-left", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        _ = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: h.root.appendingPathComponent("Support"))
        #expect(!FileManager.default.fileExists(atPath: left.path))
    }
}
