import AppKit
import GRDB
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Naming a highlight theme or set, through the sheet it is named in and what
/// the highlight editor saves it with.
@MainActor
struct HighlightNamingTests {
    @MainActor @Observable final class Typed {
        var name = "Promises"
        var description = "What God has said"
    }

    private struct Sheet: View {
        @Bindable var typed: Typed
        let save: @MainActor () async throws -> Void

        var body: some View {
            HighlightNameSheet(
                title: "Name It", prompt: "Name", action: "Save",
                name: $typed.name, description: $typed.description, save: save
            ) { Text("Underline") }
        }
    }

    /// Presses Save in the sheet, or Return, and gives what it says once that
    /// is over.
    private func pressSave(_ typed: Typed, byReturn: Bool = false, save: @escaping @MainActor () async throws -> Void) async throws -> [String] {
        var isOver = false
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 460, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let view = NSHostingView(rootView: Sheet(typed: typed) {
            defer { isOver = true }
            try await save()
        }.environment(\.accessibilityEnabled, true))
        window.contentView = view
        @MainActor func turns() async {
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
        }
        var said: [String] = []
        try await withAssistiveReading {
            await turns()
            if byReturn {
                let press = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                try #require(window.performKeyEquivalent(with: press))
            } else {
                try #require(SpokenElement.all(in: view).first { $0.name == "Save" }).press()
            }
            var left = 20_000
            while left > 0, !isOver {
                left -= 1
                await turns()
            }
            try #require(isOver)
            await turns()
            said = SpokenElement.all(in: view).map(\.name)
        }
        return said
    }

    private func withLibrary(_ check: (LampLibrary, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await check(LampLibrary(rootURL: root), root)
    }

    private func theme(_ typed: Typed, in set: String) -> LampHighlightTheme {
        LampHighlightTheme(setID: set, color: "FFCC00", style: .highlight, name: typed.name, description: typed.description)
    }

    @Test func aThemeIsNamedBeforeAnythingIsHighlighted() async throws {
        try await withLibrary { library, _ in
            // As the editor and the reader's palette name the default set.
            let mine = "personal-highlights:\(LampTranslationID.original("KJV"))", typed = Typed()
            var saved = false
            _ = try await pressSave(typed) {
                try await VerseHighlightEditorView.save(theme(typed, in: mine), translationID: "KJV", in: library)
                saved = true
            }
            #expect(saved)
            #expect(try await library.highlightThemes(setID: mine) == [theme(typed, in: mine)])
            #expect(try await library.highlightSets().map(\.id) == [mine])
            #expect(try await library.verseHighlights().isEmpty)
        }
    }

    @Test func returnSavesTheName() async throws {
        var saves = 0
        _ = try await pressSave(Typed(), byReturn: true) { saves += 1 }
        #expect(saves == 1)
    }

    @Test func aThemeForASetDeletedElsewhereIsRefusedInTheSheet() async throws {
        try await withLibrary { library, _ in
            let study = try await library.saveHighlightSet(LampHighlightSet(name: "Study", translationID: "KJV"))
            try await library.deleteHighlightSet(id: study.id)
            let typed = Typed()
            let said = try await pressSave(typed) {
                try await VerseHighlightEditorView.save(theme(typed, in: study.id), translationID: "KJV", in: library)
            }
            #expect(said.contains { $0.contains("This highlight set has been deleted.") }, "\(said)")
            #expect(typed.name == "Promises" && typed.description == "What God has said")
            #expect(try await library.highlightSets().isEmpty)
        }
    }

    @Test func aRefusalIsSaidInTheSheetInPlainWords() async throws {
        try await withLibrary { library, root in
            _ = try await library.highlightSets()
            let db = try DatabaseQueue(path: root.appendingPathComponent("UserData.sqlite").path)
            try await db.write {
                try $0.execute(sql: "CREATE TRIGGER refuse BEFORE INSERT ON highlight_sets BEGIN SELECT RAISE(ABORT, 'refused'); END")
            }
            let typed = Typed(), mine = "personal-highlights:\(LampTranslationID.original("KJV"))"
            for (words, save) in [
                ("Lamp couldn’t save this theme.", { @MainActor in
                    try await VerseHighlightEditorView.save(theme(typed, in: mine), translationID: "KJV", in: library)
                }),
                ("Lamp couldn’t create this set.", { @MainActor in
                    _ = try await VerseHighlightEditorView.save(
                        LampHighlightSet(name: typed.name, translationID: "KJV"), in: library)
                }),
            ] as [(String, @MainActor () async throws -> Void)] {
                let said = try await pressSave(typed, save: save)
                #expect(said.contains { $0.contains(words) }, "\(said)")
                #expect(!said.contains { $0.contains("refused") || $0.contains("SQLite") }, "\(said)")
                #expect(typed.name == "Promises" && typed.description == "What God has said")
            }
        }
    }
}
