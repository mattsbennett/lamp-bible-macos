import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct PresentationDeckSyncTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func library(_ name: String, in root: URL) throws -> URL {
        let library = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        return library
    }

    @discardableResult
    private func save(_ deck: LampPresentationDeck, in library: URL, at offset: TimeInterval) throws -> URL {
        let url = try LampPresentationDeckStore(rootURL: library).save(deck)
        try FileManager.default.setAttributes(
            [.modificationDate: base.addingTimeInterval(offset)],
            ofItemAtPath: url.path
        )
        return url
    }

    private func titles(in library: URL) throws -> [String] {
        try LampPresentationDeckStore(rootURL: library).decks().map(\.title)
    }

    /// Publishes one Mac's library and pulls it into another's, through a real
    /// sync archive, as a sync does.
    private func sync(from source: URL, to destination: URL, in root: URL) async throws {
        let outgoing = root.appendingPathComponent("outgoing-\(UUID().uuidString)", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: source, to: outgoing, installID: "mac")
        let archive = try LampSyncArchive.decode(
            compressedData: LampSyncArchive.create(from: outgoing).compressedData()
        )
        let incoming = root.appendingPathComponent("incoming-\(UUID().uuidString)", isDirectory: true)
        try archive.extract(to: incoming)
        try await LampWorkspaceSync.importPortableWorkspaces(from: incoming, into: destination)
    }

    @Test func aDeckBuiltOnOneMacAppearsOnTheOther() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        let deck = LampPresentationDeck.starter(title: "Psalm 23")
        try save(deck, in: macA, at: 0)

        try await sync(from: macA, to: macB, in: root)

        #expect(try LampPresentationDeckStore(rootURL: macB).deck(id: deck.id) == deck)
    }

    @Test func theMostRecentlySavedCopyWins() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        var deck = LampPresentationDeck.starter(title: "Draft")
        try save(deck, in: macA, at: 0)
        try await sync(from: macA, to: macB, in: root)

        deck.title = "Edited on Mac B"
        try save(deck, in: macB, at: 60)
        deck.title = "Older edit on Mac A"
        try save(deck, in: macA, at: 30)

        try await sync(from: macA, to: macB, in: root)
        #expect(try titles(in: macB) == ["Edited on Mac B"])
        try await sync(from: macB, to: macA, in: root)
        #expect(try titles(in: macA) == ["Edited on Mac B"])
    }

    @Test func aDeletionReachesTheOtherMac() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        let kept = LampPresentationDeck.starter(title: "Kept")
        let removed = LampPresentationDeck.starter(title: "Removed")
        try save(kept, in: macA, at: 0)
        try save(removed, in: macA, at: 0)
        try await sync(from: macA, to: macB, in: root)
        #expect(try titles(in: macB) == ["Kept", "Removed"])

        try LampPresentationDeckSync.recordDeletion(of: removed.id, in: macA, at: base.addingTimeInterval(10))
        try LampPresentationDeckStore(rootURL: macA).delete(id: removed.id)
        try await sync(from: macA, to: macB, in: root)

        #expect(try titles(in: macB) == ["Kept"])
    }

    @Test func anOlderCopyCannotBringADeletedDeckBack() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        let deck = LampPresentationDeck.starter(title: "Removed")
        try save(deck, in: macA, at: 0)
        try await sync(from: macA, to: macB, in: root)

        // Deleted on Mac A, then Mac B — which still has it — publishes first.
        try LampPresentationDeckSync.recordDeletion(of: deck.id, in: macA, at: base.addingTimeInterval(10))
        try LampPresentationDeckStore(rootURL: macA).delete(id: deck.id)
        try await sync(from: macB, to: macA, in: root)

        #expect(try titles(in: macA).isEmpty)
    }

    @Test func aDeckEditedAfterItsDeletionIsKept() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        var deck = LampPresentationDeck.starter(title: "Draft")
        try save(deck, in: macA, at: 0)
        try await sync(from: macA, to: macB, in: root)

        try LampPresentationDeckSync.recordDeletion(of: deck.id, in: macA, at: base.addingTimeInterval(10))
        try LampPresentationDeckStore(rootURL: macA).delete(id: deck.id)
        deck.title = "Still wanted"
        try save(deck, in: macB, at: 20)

        try await sync(from: macA, to: macB, in: root)
        #expect(try titles(in: macB) == ["Still wanted"])
        try await sync(from: macB, to: macA, in: root)
        #expect(try titles(in: macA) == ["Still wanted"])
    }

    @Test func deletionsAreRememberedAcrossLaterSyncs() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root), macB = try library("Mac B", in: root)
        let macC = try library("Mac C", in: root)
        let deck = LampPresentationDeck.starter(title: "Removed")
        try save(deck, in: macA, at: 0)
        try await sync(from: macA, to: macC, in: root)

        try LampPresentationDeckSync.recordDeletion(of: deck.id, in: macA, at: base.addingTimeInterval(10))
        try LampPresentationDeckStore(rootURL: macA).delete(id: deck.id)
        // Mac B learns of the deletion, then passes it on to Mac C.
        try await sync(from: macA, to: macB, in: root)
        try await sync(from: macB, to: macC, in: root)

        #expect(try titles(in: macC).isEmpty)
    }

    @Test func unreadableOrMisplacedDecksAreLeftOut() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macA = try library("Mac A", in: root)
        let decks = LampPresentationDeckStore(rootURL: macA).decksDirectoryURL
        try FileManager.default.createDirectory(at: decks, withIntermediateDirectories: true)
        try Data("not a deck".utf8).write(to: decks.appendingPathComponent("broken.lampdeck"))
        try save(LampPresentationDeck.starter(title: "Good"), in: macA, at: 0)

        let outgoing = root.appendingPathComponent("outgoing", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macA, to: outgoing, installID: "mac")
        let paths = try LampSyncArchive.create(from: outgoing).entries.map(\.path)

        #expect(paths.filter { $0.hasSuffix(".lampdeck") }.count == 1)
        #expect(!paths.contains { $0.hasSuffix("broken.lampdeck") })
    }

    @Test func importedDecksStayInsideTheLibrary() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let macB = try library("Mac B", in: root)
        let incoming = root.appendingPathComponent("incoming/Workspaces/Presentations", isDirectory: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let deck = LampPresentationDeck.starter(title: "Linked")
        let data = try LampPresentationDeckStore(rootURL: macB).encoded(deck)
        // A link standing in for a deck must not be followed out of the backup.
        let outside = root.appendingPathComponent("outside.lampdeck")
        try data.write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: incoming.appendingPathComponent("linked.lampdeck"),
            withDestinationURL: outside
        )

        try LampPresentationDeckSync.importDecks(from: root.appendingPathComponent("incoming"), into: macB)

        #expect(try titles(in: macB).isEmpty)
    }
    /// A pass applies the other device's record of deleted decks every time
    /// it runs, and an unchanged one is not written back.
    ///
    /// The write itself was harmless; its date was not. Anything that reads
    /// the library to see whether this Mac has work to publish would find
    /// this file newly written after every pass, and publish again
    /// (`LampSyncLocalWork`).
    @Test func applyingAnUnchangedRecordOfDeletedDecksWritesNothing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library("mac", in: root)
        try LampPresentationDeckSync.recordDeletion(of: "easter", in: library, at: base)
        let ledger = library
            .appendingPathComponent(LampPresentationDeckStore.directoryName, isDirectory: true)
            .appendingPathComponent(LampPresentationDeckSync.deletionsFilename)
        try FileManager.default.setAttributes(
            [.modificationDate: base], ofItemAtPath: ledger.path
        )

        let incoming = try LampPresentationDeckSync.deletions(in: library)
        _ = try LampPresentationDeckSync.applyDeletions(incoming, in: library)

        let written = try FileManager.default.attributesOfItem(atPath: ledger.path)[.modificationDate] as? Date
        #expect(written == base, "an unchanged ledger was rewritten")
        // And the record itself is intact, which is what the write was for.
        #expect(try LampPresentationDeckSync.deletions(in: library).deletedAt.keys.sorted() == ["easter"])
    }

    /// One that has moved is written, because from then on this is what every
    /// device reads.
    @Test func applyingAnewDeckDeletionIsWrittenDown() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library("mac", in: root)

        var incoming = LampPresentationDeckDeletionLedger()
        incoming.record("christmas", at: base)
        _ = try LampPresentationDeckSync.applyDeletions(incoming, in: library)

        #expect(try LampPresentationDeckSync.deletions(in: library).deletedAt.keys.sorted() == ["christmas"])
    }

}

struct PresentationAssetSyncTests {
    @Test func tiedImageEditsConvergeAcrossTheMacSyncAdapter() throws {
        let first = try makeLibrary(), second = try makeLibrary(), backup = try makeLibrary()
        defer {
            for root in [first, second, backup] { try? FileManager.default.removeItem(at: root) }
        }
        let subject = deck(named: "Pictures", usingAsset: "photo.jpg")
        try LampPresentationDeckStore(rootURL: first).save(subject)
        try LampPresentationDeckStore(rootURL: second).save(subject)
        try writeAsset("photo.jpg", "alpha", in: first)
        try writeAsset("photo.jpg", "zeta", in: second)
        try LampPresentationDeckSync.exportDecks(from: second, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: first)
        #expect(assetContents("photo.jpg", in: first) == "zeta")
        try LampPresentationDeckSync.exportDecks(from: first, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: second)
        #expect(assetContents("photo.jpg", in: second) == "zeta")
    }

    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-asset-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func deck(named title: String, usingAsset name: String?) -> LampPresentationDeck {
        var deck = LampPresentationDeck.starter(title: title)
        if let name {
            deck.slides.append(
                LampPresentationSlide(
                    layout: .image,
                    blocks: [
                        LampPresentationBlock(
                            kind: .image,
                            assetPath: "\(LampPresentationDeckStore.assetsDirectoryName)/\(name)",
                            altText: "A picture"
                        ),
                    ]
                )
            )
        }
        return deck
    }

    @discardableResult
    private func writeAsset(
        _ name: String,
        _ contents: String,
        in library: URL,
        at offset: TimeInterval = 0
    ) throws -> URL {
        let directory = LampPresentationDeckStore(rootURL: library).assetsDirectoryURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: base.addingTimeInterval(offset)],
            ofItemAtPath: url.path
        )
        return url
    }

    private func assetContents(_ name: String, in library: URL) -> String? {
        let url = LampPresentationDeckStore(rootURL: library).assetsDirectoryURL
            .appendingPathComponent(name)
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("An image reaches the other Mac with its deck")
    func assetsTravelWithDecks() throws {
        let macA = try makeLibrary()
        let macB = try makeLibrary()
        let backup = try makeLibrary()

        let deck = deck(named: "Pictures", usingAsset: "photo.jpg")
        try LampPresentationDeckStore(rootURL: macA).save(deck)
        try writeAsset("photo.jpg", "first", in: macA)

        try LampPresentationDeckSync.exportDecks(from: macA, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: macB)

        #expect(assetContents("photo.jpg", in: macB) == "first")
    }

    @Test("The most recently saved copy of an image wins")
    func newestImageWins() throws {
        let macA = try makeLibrary()
        let macB = try makeLibrary()
        let backup = try makeLibrary()

        let deck = deck(named: "Pictures", usingAsset: "photo.jpg")
        try LampPresentationDeckStore(rootURL: macA).save(deck)
        try LampPresentationDeckStore(rootURL: macB).save(deck)
        try writeAsset("photo.jpg", "newer", in: macA, at: 500)
        try writeAsset("photo.jpg", "older", in: macB, at: 100)

        try LampPresentationDeckSync.exportDecks(from: macA, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: macB)

        #expect(assetContents("photo.jpg", in: macB) == "newer")
    }

    @Test("An older incoming image does not overwrite a newer local one")
    func olderImageIsRefused() throws {
        let macA = try makeLibrary()
        let macB = try makeLibrary()
        let backup = try makeLibrary()

        let deck = deck(named: "Pictures", usingAsset: "photo.jpg")
        try LampPresentationDeckStore(rootURL: macA).save(deck)
        try LampPresentationDeckStore(rootURL: macB).save(deck)
        try writeAsset("photo.jpg", "older", in: macA, at: 100)
        try writeAsset("photo.jpg", "newer", in: macB, at: 500)

        try LampPresentationDeckSync.exportDecks(from: macA, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: macB)

        #expect(assetContents("photo.jpg", in: macB) == "newer")
    }

    @Test("Sync never deletes an image, so a deck in flight cannot lose its picture")
    func syncDoesNotDeleteAssets() throws {
        let macA = try makeLibrary()
        let macB = try makeLibrary()
        let backup = try makeLibrary()

        try LampPresentationDeckStore(rootURL: macA).save(deck(named: "Empty", usingAsset: nil))
        try writeAsset("kept.jpg", "still here", in: macB)

        try LampPresentationDeckSync.exportDecks(from: macA, to: backup)
        try LampPresentationDeckSync.importDecks(from: backup, into: macB)

        #expect(assetContents("kept.jpg", in: macB) == "still here")
    }

    @Test("Pruning removes only images no deck references")
    func pruneKeepsReferencedAssets() throws {
        let library = try makeLibrary()
        try LampPresentationDeckStore(rootURL: library).save(deck(named: "Used", usingAsset: "used.jpg"))
        try writeAsset("used.jpg", "keep", in: library)
        try writeAsset("orphan.jpg", "drop", in: library)

        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)

        #expect(assetContents("used.jpg", in: library) == "keep")
        #expect(assetContents("orphan.jpg", in: library) == nil)
    }

    /// A design's still that only an undo would bring back, and a picture
    /// only a redo would: each kept while a history could bring it back, or
    /// while the deck on screen names it, from the moment an undo restores
    /// it, and pruned once none can (Codex, on item 10's fifth commit).
    @Test("Pruning keeps what an open history's undo or redo would bring back")
    func pruneKeepsWhatAHistoryHolds() throws {
        let library = try makeLibrary()
        let still = "cards-\(UUID().uuidString.prefix(8).lowercased())0123abcd.jpg"
        let picture = "picture-\(UUID().uuidString).jpg"
        var undone = deck(named: "Undone", usingAsset: nil)
        undone.slides[0].design = LampPresentationSlideDesign(page: "lamp/kit/templates/cards.html", still: "Assets/\(still)")
        let redone = deck(named: "Redone", usingAsset: picture)
        // The deck before an edit, and the one it made, on screen.
        let history = LampDeckEditHistory()
        history.onScreen = deck(named: "Plain", usingAsset: nil)
        history.record(undone)
        try writeAsset(still, "undo", in: library)
        try writeAsset(picture, "redo", in: library)

        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(still, in: library) == "undo")
        #expect(assetContents(picture, in: library) == nil)

        // Undone: the deck undone to is on screen as the undo returns it,
        // before anything else says so, and the deck undone from is a redo.
        try writeAsset(picture, "redo", in: library)
        #expect(history.undo(from: redone) == undone)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(still, in: library) == "undo")
        #expect(assetContents(picture, in: library) == "redo")

        // Redone: the same, the other way.
        #expect(history.redo(from: undone) == redone)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(still, in: library) == "undo")
        #expect(assetContents(picture, in: library) == "redo")

        history.forget()
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(picture, in: library) == nil)
        #expect(assetContents(still, in: library) == nil)
    }

    /// A drawing that lands puts its deck on screen before the edit is
    /// recorded: the deck it replaces stays held until it is, so its still
    /// is there for the undo the record makes (Codex, round 7 on item 10's
    /// fifth commit).
    @Test("The deck leaving the screen is held until the history records it")
    func theDeckLeavingTheScreenIsHeldUntilRecorded() throws {
        let library = try makeLibrary()
        let first = "cards-\(UUID().uuidString.prefix(8).lowercased())0123abcd.jpg"
        var before = deck(named: "First", usingAsset: nil)
        before.slides[0].design = LampPresentationSlideDesign(page: "lamp/kit/templates/cards.html", still: "Assets/\(first)")
        let history = LampDeckEditHistory()
        history.onScreen = before
        try writeAsset(first, "first", in: library)

        history.onScreen = deck(named: "Second", usingAsset: nil)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(first, in: library) == "first")

        history.record(before)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(first, in: library) == "first")

        history.forget()
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(first, in: library) == nil)
    }

    /// A still drawn again under a name that already exists, unused, as a
    /// prune runs: its hold taken, and the file written again, after the
    /// prune read the holds and before it removes. The prune checks the
    /// holds once more as it removes, so the still stays (Codex, round 5
    /// on item 10's fifth commit).
    @Test("A name held after the prune read the holds is kept")
    func aNameHeldAfterThePruneReadTheHoldsIsKept() throws {
        let library = try makeLibrary()
        let still = "cards-\(UUID().uuidString.prefix(8).lowercased())0123abcd.jpg"
        try writeAsset(still, "old", in: library)
        var hold: LampPresentationAssetHolds.Hold?
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library, fileManager: .default) {
            hold = LampPresentationAssetHolds.hold(names: [still])
            try writeAsset(still, "again", in: library)
        }
        #expect(assetContents(still, in: library) == "again")
        hold?.release()
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(still, in: library) == nil)
    }

    /// A picture Studio adds is held from before it is written until the
    /// edit naming it is on screen, and then by the deck on screen until it
    /// is saved: a prune in either window keeps it, and once neither holds
    /// it and no saved deck names it, it goes (core record 0137).
    @Test("A picture added before autosave survives a prune")
    func aPictureAddedBeforeAutosaveSurvivesAPrune() throws {
        let library = try makeLibrary()
        let picture = "picture-\(UUID().uuidString).jpg"
        let history = LampDeckEditHistory()
        history.onScreen = deck(named: "Before", usingAsset: nil)
        history.holdUntilOnScreen([picture])
        try writeAsset(picture, "new", in: library)

        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(picture, in: library) == "new")

        let after = deck(named: "After", usingAsset: picture)
        history.onScreen = after
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(picture, in: library) == "new")

        // Removed by the next edit, recorded as Studio records it: held as
        // what an undo would bring back, until the history is let go.
        history.record(after)
        history.onScreen = deck(named: "Removed", usingAsset: nil)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(picture, in: library) == "new")
        history.forget()
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(assetContents(picture, in: library) == nil)
    }

    @Test("An image shared by two decks survives deleting one of them")
    func pruneKeepsSharedAssets() throws {
        let library = try makeLibrary()
        let store = LampPresentationDeckStore(rootURL: library)
        try store.save(deck(named: "First", usingAsset: "shared.jpg"))
        var second = deck(named: "Second", usingAsset: "shared.jpg")
        second.id = "second-deck"
        try store.save(second)
        try writeAsset("shared.jpg", "keep", in: library)

        try store.delete(id: second.id)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)

        #expect(assetContents("shared.jpg", in: library) == "keep")
    }

}
