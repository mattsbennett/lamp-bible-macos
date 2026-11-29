import Foundation
import Testing
@testable import LampBibleMac

/// A writing is edited in one place at a time
/// (`lamp-bible-core/Documentation/PageTextHandOffPlan.md`).
@MainActor
struct OpenWritingEditorsTests {
    @Test func aSecondEditorOnAWritingIsTurnedAway() {
        let writing = "w-\(UUID().uuidString)", other = "w-\(UUID().uuidString)"
        let first = UUID(), second = UUID()
        defer {
            OpenWritingEditors.unregister(writingID: writing, token: first)
            OpenWritingEditors.unregister(writingID: other, token: second)
        }
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: first))
        #expect(!OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: second))
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: other, token: second), "another writing is its own")
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: first), "its holder claims it again")
    }

    @Test func aWritingLetGoCanBeOpenedAgain() {
        let writing = "w-\(UUID().uuidString)"
        let first = UUID(), second = UUID()
        defer { OpenWritingEditors.unregister(writingID: writing, token: second) }
        _ = OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: first)
        OpenWritingEditors.unregister(writingID: writing, token: first)
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: second))
    }
}
