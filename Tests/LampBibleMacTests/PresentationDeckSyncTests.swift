import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct PresentationAssetSyncTests {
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

    /// One kept file that can't be read stops every picture's removal. The
    /// deletion before it stands, and the log names the file.
    @Test func whatStopsAPruneIsLogged() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        let store = LampPresentationDeckStore(rootURL: library)
        let deck = deck(named: "Used", usingAsset: nil)
        try store.save(deck)
        try writeAsset("orphan.jpg", "drop", in: library)
        let kept = store.deckFileURL(for: deck.id).appendingPathExtension("kept")
        try Data(#"{"id":"used"}"#.utf8).write(to: kept)
        var logged: [String] = []
        LampPresentationDeckSync.pruneAssetsAfterRemovingDecks(in: library) { logged.append($0) }
        #expect(logged.count == 1 && logged.first?.contains(kept.lastPathComponent) == true)
        #expect(assetContents("orphan.jpg", in: library) == "drop")
        try FileManager.default.removeItem(at: kept)
        LampPresentationDeckSync.pruneAssetsAfterRemovingDecks(in: library) { logged.append($0) }
        #expect(logged.count == 1 && assetContents("orphan.jpg", in: library) == nil)
        // No caller drops it.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        for case let file as URL in try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        where file.pathExtension == "swift" {
            #expect(try !String(contentsOf: file, encoding: .utf8).contains("try? LampPresentationDeckSync.pruneUnreferencedAssets"),
                    "\(file.lastPathComponent)")
        }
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

    /// The deck it was a draft of has gone, and the draft is still offered.
    @Test func pruneKeepsWhatADraftShows() throws {
        let library = try makeLibrary(), support = library.appendingPathComponent("Support")
        let draft = deck(named: "", usingAsset: "drafted.jpg")
        try LampSlideStudioDrafts.write(draft, inApplicationSupport: support)
        try LampPresentationDeckStore(rootURL: library).save(deck(named: "Another", usingAsset: nil))
        try writeAsset("drafted.jpg", "draft", in: library)

        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library, applicationSupportURL: support)
        #expect(assetContents("drafted.jpg", in: library) == "draft")

        LampSlideStudioDrafts.discard(forDeck: draft.id, inApplicationSupport: support)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library, applicationSupportURL: support)
        #expect(assetContents("drafted.jpg", in: library) == nil)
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
