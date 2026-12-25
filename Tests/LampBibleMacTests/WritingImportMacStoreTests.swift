import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// A writing import applied and undone through the Mac's own store, as the
/// app does, not through the library: the store calls the library by name,
/// so it must reach the library's deck methods, not a default.
struct WritingImportMacStoreTests {
    private let onePixelPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// A folder holding one writing, its deck and the deck's picture, and the
    /// library to import it into.
    private func folderWithADeck() throws -> (root: URL, folder: URL, library: LampLibrary) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mac-writing-import-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true
        )
        try "# Watch\n\nBe ready.".write(to: folder.appendingPathComponent("watch.md"), atomically: true, encoding: .utf8)
        let deck = LampPresentationDeck(id: "deck-watch", title: "Watch", slides: [
            LampPresentationSlide(layout: .image, blocks: [
                .init(kind: .title, text: "Watch"),
                .init(kind: .image, assetPath: "Assets/cover.png", altText: "Cover"),
            ]),
        ])
        try JSONEncoder().encode(deck).write(to: folder.appendingPathComponent("watch.lampdeck"))
        try onePixelPNG.write(to: folder.appendingPathComponent("Assets/cover.png"))
        return (root, folder, LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true)))
    }

    @Test func aDeckBesideAWritingIsSavedWithItsPictureAndUndoTakesItAway() async throws {
        let (root, folder, library) = try folderWithADeck()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampMacWritingImportStore(library: library)

        let plan = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: store, workspace: LampWritingImportNoWorkspace())
        #expect(plan.items.map(\.action) == [.create, .create])
        let result = try await LampWritingImport.apply(plan, selecting: Set(plan.items.map(\.id)), to: store, workspace: LampWritingImportNoWorkspace())
        #expect(result.failed.map(\.reason) == [])
        #expect(result.imported.map(\.kind) == [.writing, .deck])

        let decks = LampPresentationDeckStore(rootURL: library.rootURL)
        let deck = try #require(try decks.deck(id: "deck-watch"))
        #expect(try await store.importableDecks() == [deck])
        let asset = try #require(deck.slides.flatMap(\.blocks).compactMap(\.assetPath).first)
        #expect(asset != "Assets/cover.png", "stored under a name of the deck's own")
        #expect(try Data(contentsOf: decks.decksDirectoryURL.appendingPathComponent(asset)) == onePixelPNG)

        let undone = try await LampWritingImport.undo(result.undo, in: store, workspace: LampWritingImportNoWorkspace())
        #expect(Set(undone.undone) == ["Watch"] && undone.undone.count == 2)
        #expect(try decks.deck(id: "deck-watch") == nil)
        #expect(try LampPresentationDeckSync.deletions(in: library.rootURL).deletedAt.keys.sorted() == ["deck-watch"],
                "other Macs hear the deck was taken away")
        #expect(try await library.personalDevotionals().isEmpty)
    }

    /// An undo takes away only the version the import saved, and not where
    /// the other Macs couldn't be told.
    @Test func anUndoneDeckIsDeletedOnlyWithItsRecord() async throws {
        let (root, _, library) = try folderWithADeck()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampMacWritingImportStore(library: library), decks = LampPresentationDeckStore(rootURL: library.rootURL)
        var deck = LampPresentationDeck.starter(title: "Watch")
        try decks.save(deck)
        let imported = deck
        deck.title = "Watch, revised"
        try decks.save(deck)
        #expect(try await !store.deleteImportedDeck(id: deck.id, expecting: imported))
        #expect(try LampPresentationDeckSync.deletions(in: library.rootURL).isEmpty)
        let record = decks.decksDirectoryURL.appendingPathComponent(LampPresentationDeckSync.deletionsFilename)
        try Data("{".utf8).write(to: record)
        await #expect(throws: LampPresentationDeckSync.MirrorDeletionRefusal.self) {
            _ = try await store.deleteImportedDeck(id: deck.id, expecting: deck)
        }
        #expect(try decks.deck(id: deck.id) == deck && Data(contentsOf: record) == Data("{".utf8))
    }

    /// Imported again once its deck is in the library, the folder's deck is
    /// compared with the library's copy: unchanged, it is left; changed in
    /// Slide Studio since, it waits to be chosen, and is never a second deck.
    @Test func aDeckAlreadyInTheLibraryIsComparedNotAddedAgain() async throws {
        let (root, folder, library) = try folderWithADeck()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampMacWritingImportStore(library: library)
        let first = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: store, workspace: LampWritingImportNoWorkspace())
        _ = try await LampWritingImport.apply(first, selecting: Set(first.items.map(\.id)), to: store, workspace: LampWritingImportNoWorkspace())

        let again = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: store, workspace: LampWritingImportNoWorkspace())
        #expect(again.items.map(\.action) == [.unchanged, .unchanged])

        let decks = LampPresentationDeckStore(rootURL: library.rootURL)
        var edited = try #require(try decks.deck(id: "deck-watch"))
        edited.title = "Watch, revised"
        try decks.save(edited)
        let third = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: store, workspace: LampWritingImportNoWorkspace())
        #expect(third.items.map(\.action) == [.unchanged, .conflict])
        let ticked = Set(third.items.filter(\.importsByDefault).map(\.id))
        #expect(ticked.isEmpty)
        let result = try await LampWritingImport.apply(third, selecting: ticked, to: store, workspace: LampWritingImportNoWorkspace())
        #expect(result.imported.isEmpty)
        #expect(try decks.decks().map(\.title) == ["Watch, revised"], "one deck, as edited")
    }
}
