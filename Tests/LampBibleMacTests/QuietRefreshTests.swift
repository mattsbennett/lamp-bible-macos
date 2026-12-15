import Combine
import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// A read of the library a sync pass asks for while the reader works
/// (`decisions/0061`): no overlay, and nothing published that did not change.
@MainActor
struct QuietRefreshTests {
    private func model() async throws -> (LibraryModel, LampLibrary, URL, TemporaryDefaults) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-quiet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.savePersonalDevotional(LampDevotional(
            id: "advent", moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Advent", content: "A writing.", isEditable: true
        ))
        let temporary = TemporaryDefaults("lamp.quiet.")
        let defaults = temporary.defaults
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refresh().value
        await model.restOfTheLibraryRead?.value
        return (model, library, root, temporary)
    }

    /// Every field the library publishes, counted as it is set.
    private func counting(_ model: LibraryModel, into count: @escaping (String) -> Void) -> [AnyCancellable] {
        func watch<P: Publisher>(_ name: String, _ publisher: P) -> AnyCancellable where P.Failure == Never {
            publisher.dropFirst().sink { _ in count(name) }
        }
        return [
            watch("modules", model.$modules), watch("highlightSets", model.$highlightSets),
            watch("plans", model.$plans), watch("selectedPlanIDs", model.$selectedPlanIDs),
            watch("completedReadingIDs", model.$completedReadingIDs), watch("devotionals", model.writings.changes),
            watch("quizModules", model.$quizModules), watch("errorMessage", model.$errorMessage),
            watch("translationBookNames", model.$translationBookNames),
            model.$isRefreshing.sink { if $0 { count("isRefreshing") } },
        ]
    }

    @Test func aQuietReadThatFindsNothingNewPublishesNothing() async throws {
        let (model, _, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        var published: [String] = []
        let watching = counting(model) { published.append($0) }
        defer { watching.forEach { $0.cancel() } }

        await model.refresh(quiet: true).value
        await model.restOfTheLibraryRead?.value

        #expect(published.isEmpty, "\(published)")
    }

    @Test func aQuietReadStillTakesInWhatChanged() async throws {
        let (model, library, root, temporary) = try await model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await library.savePersonalDevotional(LampDevotional(
            id: "lent", moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Lent", content: "Another, from another device.", isEditable: true
        ))
        var published: [String] = []
        let watching = counting(model) { published.append($0) }
        defer { watching.forEach { $0.cancel() } }

        await model.refresh(quiet: true).value
        await model.restOfTheLibraryRead?.value

        #expect(model.devotionals.contains { $0.id == "lent" })
        #expect(!published.contains("isRefreshing"), "no overlay")
    }
}
