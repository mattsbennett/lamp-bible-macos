import Foundation
import GRDB
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Highlighting words that already carry highlights, through what the reader
/// view hands its controls: the old marks go and the new ones are saved
/// together, or nothing changes.
@MainActor
struct ReaderHighlightReplacementTests {
    private let first = 43_003_016, second = 43_003_017

    @Test(arguments: [
        "INSERT ON highlights WHEN NEW.color = '34C759' AND NEW.ref = 43003016",
        "INSERT ON highlights WHEN NEW.color = '34C759' AND NEW.ref = 43003017",
        "DELETE ON highlights WHEN OLD.ref = 43003017",
    ])
    func wordsAreHighlightedAgainInOneStepOrNotAtAll(refusal: String) async throws {
        let temporary = TemporaryDefaults("lamp.highlight-replacement.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root)
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let study = try await library.saveHighlightSet(.init(name: "Study", translationID: "KJV"))
        func mark(_ reference: Int, _ start: Int, _ end: Int, in set: String? = nil) async throws {
            try await library.saveVerseHighlight(
                translationID: "KJV", reference: reference, startOffset: start, endOffset: end,
                color: "FFCC00", setID: set
            )
        }
        // Inside the words chosen, in two sets and two verses; then one that
        // reaches past them, which stays.
        try await mark(first, 4, 9)
        try await mark(first, 12, 20, in: study.id)
        try await mark(second, 0, 5)
        try await mark(second, 3, 30)
        let before = try await library.verseHighlights()
        let ledger = try await library.personalDeletionLedger()

        let reader = TranslationReaderView(
            model: model, workspace: ReaderWorkspace(), isShown: true, planReadingMode: .constant(nil),
            readerSidebar: .constant(.chat), lexicalHoverStore: ReaderLexicalHoverStore(),
            isSidebarTransitioning: false, showImporter: {}
        )
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        var actions = reader.highlighterActions(studyPane: pane, noteDeletion: .constant(nil))
        actions.translation = { "KJV" }
        actions.highlights = { reference in before.filter { $0.reference == reference } }
        let highlighter = ReaderHighlighter(defaults: temporary.defaults)
        highlighter.actions = actions
        let words = ReaderHighlighter.Target.words([
            .init(reference: first, start: 0, end: 25), .init(reference: second, start: 0, end: 10),
        ], text: "")

        let db = try DatabaseQueue(path: root.appendingPathComponent("UserData.sqlite").path)
        try await db.write {
            try $0.execute(sql: "CREATE TRIGGER refuse BEFORE \(refusal) BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        await highlighter.apply("34C759", style: .highlight, to: words)?.value
        #expect(try await library.verseHighlights() == before)
        #expect(try await library.personalDeletionLedger() == ledger)
        #expect(model.errorMessage != nil)

        try await db.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        await highlighter.apply("34C759", style: .highlight, to: words)?.value
        let after = try await library.verseHighlights()
        #expect(after.map { [$0.reference, $0.startOffset, $0.endOffset] } == [
            [first, 0, 25], [second, 0, 10], [second, 3, 30],
        ])
        #expect(after.map(\.color) == ["34C759", "34C759", "FFCC00"])
        // Named by the translation's first ID, as every device names it.
        #expect(after.allSatisfy { $0.setID == "personal-highlights:\(LampTranslationID.original("KJV"))" })
        let recorded = try await library.personalDeletionLedger()
        for old in before {
            #expect(recorded.isDeleted(.highlight, old.key.ledgerKey, itemModified: nil) == (old.endOffset != 30))
        }
    }
}
