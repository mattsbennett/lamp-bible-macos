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

        let found = try LampSlideStudioOpening.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store).found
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
            #expect(try LampSlideStudioOpening.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store).found == .nothing(said))
            #expect(try files(in: store) == [file.lastPathComponent: bytes])
        }
        // One put there between the look and the save, too.
        try FileManager.default.removeItem(at: file)
        let real = Self.later(Self.id)
        let raced = try LampSlideStudioOpening.open(deck: Self.id, orWriting: nil, new: Self.new(), in: store) {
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
        #expect(try LampSlideStudioOpening.open(deck: "elsewhere", orWriting: nil, new: new, in: store).found == .nothing(
            "This presentation isn’t in your library. If it’s on another device, it opens here once it has synced."))
        #expect(try files(in: store).isEmpty)
        let made = try LampSlideStudioOpening.open(deck: new.id, orWriting: nil, new: new, in: store)
        #expect(made.found == .opens(new) && made.decks == [new])
        #expect(try store.deck(id: new.id) == new)
        #expect(try LampSlideStudioOpening.open(deck: new.id, orWriting: nil, new: Self.new(), in: store).found == .opens(new))
        try store.deleteEverywhere(id: new.id)
        #expect(try LampSlideStudioOpening.open(deck: new.id, orWriting: nil, new: new, in: store).found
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
        #expect(try LampSlideStudioOpening.open(deck: nil, orWriting: "advent", new: new, in: store).found
            == .nothing("“Easter”" + Self.unreadable))
        #expect(try files(in: store).count == 2)
        try FileManager.default.removeItem(at: store.deckFileURL(for: "real"))
        #expect(try LampSlideStudioOpening.open(deck: nil, orWriting: "advent", new: new, in: store).found == .opens(new))
        #expect(try LampSlideStudioOpening.open(deck: nil, orWriting: "advent", new: Self.new("x"), in: store).found == .opens(new))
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
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: SlideStudioView(request: .init(newDeckID: Self.id))
            .environmentObject(model).environmentObject(LampPresentationRemoteHost()).defaultAppStorage(h.defaults))
        window.showOffScreen()
        func until(_ done: () -> Bool) async throws {
            while !done() {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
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
}
