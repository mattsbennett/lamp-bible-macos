import Foundation
@testable import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Core's checks of what a pass promises about an editable collection
/// (`LampSyncEditableInstallChecks`), run against this Mac's whole pass over
/// the fake server: taking another device's unchanged copy sends nothing
/// back, and a change made here while the pass downloads is sent.
extension LibrarySyncControllerPassTests {
    enum EditableCollection: String, CaseIterable, Sendable {
        case notes, highlights, writing

        /// The kind its file is published as.
        var kind: LampSyncFileKind {
            switch self {
            case .notes: .module(.notes)
            case .highlights: .module(.highlights)
            case .writing: .module(.devotionals)
            }
        }
    }

    @Test(arguments: EditableCollection.allCases)
    func anUnchangedEditableInstallSendsNothing(_ collection: EditableCollection) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let device = try await holding(collection, in: harness)
        try await LampSyncEditableInstallChecks.anUnchangedInstallSendsNothing(device)
    }

    @Test(arguments: EditableCollection.allCases)
    func aChangeMadeWhileThePassDownloadsIsSent(_ collection: EditableCollection) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let device = try await holding(collection, in: harness)
        let library = harness.library
        let armed = Counter()
        let checked: Result<Void, any Error>
        do {
            try await LampSyncEditableInstallChecks.anEditDuringAPassIsSent(device) {
                harness.server.onRequest { request in
                    // The pass's download of the file, after its gather. Not
                    // `.get`: the gather's own look for highlight modules
                    // reads with that.
                    guard request.method == .streamedGet, request.path == device.path, armed.next() == 1 else { return }
                    try await Self.addSomething(to: collection, in: library)
                }
            }
            checked = .success(())
        } catch {
            checked = .failure(error)
        }
        #expect(armed.next() > 1, "the change was made, during the download")
        #expect(try await Self.holdsTheAddition(collection, in: library), "and is still here")
        try checked.get()
        #expect(try await Self.holdsTheAddition(collection, in: Self.reading(harness.server.data(at: device.path), under: harness.root)),
                "and is in what went up")
    }

    /// The file on the server, taken into a library of its own under the
    /// harness's root, which its tear-down removes.
    private static func reading(_ data: Data?, under harnessRoot: URL) async throws -> LampLibrary {
        let root = harnessRoot.appendingPathComponent("sent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("sent.lamp")
        try #require(data).write(to: file)
        let library = LampLibrary(rootURL: root)
        do {
            _ = try await library.importPersonalStudyData(from: file)
        } catch {
            _ = try await library.importPersonalDevotional(from: file)
        }
        return library
    }

    /// A highlight set is compared by everything its module would carry,
    /// so a change to one with no highlights, which has no document, is a
    /// change too: a rename, or a theme, which the set's row doesn't carry.
    @Test func aHighlightSetIsComparedByAllItsModuleCarries() {
        let set = LampHighlightSet(id: "set-1", name: "Psalms", translationID: "KJVs", lastModified: Date(timeIntervalSince1970: 1))
        let renamed = LampHighlightSet(id: "set-1", name: "Songs", translationID: "KJVs", lastModified: Date(timeIntervalSince1970: 2))
        let theme = LampHighlightTheme(setID: "set-1", color: "FFCC00", style: .highlight, name: "Promises")
        let state = LampSyncMacPassLibrary.highlightState as (LampHighlightSet, [LampHighlightTheme], Data?) -> String
        #expect(state(set, [], nil) == state(set, [], nil))
        #expect(state(set, [], nil) != state(renamed, [], nil), "a rename")
        #expect(state(set, [], nil) != state(set, [theme], nil), "a theme")
        #expect(state(set, [], Data("a".utf8)) != state(set, [], Data("b".utf8)), "a highlight")
        #expect(state(set, [], Data("a".utf8)) != state(set, [], nil))
    }

    /// Something added, never a change to what both sides hold, so taking
    /// the other device's copy in is a merge with no conflict.
    private static func addSomething(to collection: EditableCollection, in library: LampLibrary) async throws {
        switch collection {
        case .notes:
            try await library.setPersonalVerseNote(reference: 1_001_002, content: "Added while the pass downloaded.")
        case .highlights:
            try await library.saveVerseHighlight(
                translationID: "KJVs", reference: 19_001_002, startOffset: 0, endOffset: 5, setID: "set-1"
            )
        case .writing:
            _ = try await library.savePersonalDevotional(LampDevotional(
                id: "epiphany", moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Epiphany", content: "Added while the pass downloaded.", isEditable: true
            ))
        }
    }

    private static func holdsTheAddition(_ collection: EditableCollection, in library: LampLibrary) async throws -> Bool {
        switch collection {
        case .notes: try await !library.verseNotes(reference: 1_001_002).isEmpty
        case .highlights: try await !library.verseHighlights(translationID: "KJVs", reference: 19_001_002).isEmpty
        case .writing: try await library.personalDevotionals().contains { $0.id == "epiphany" }
        }
    }

    /// The export after an install is agreed only where the collection is as
    /// the gather left it when the import begins, and nothing moved it
    /// between the import and the export.
    @Test func anInstallsExportIsAgreedOnlyWhereNothingChangedAroundIt() {
        let agreed = LampSyncMacPassLibrary.agreed as (Int?, Int, Int, Int) -> Bool
        #expect(agreed(4, 4, 6, 6))
        #expect(agreed(nil, 4, 6, 6), "nothing gathered: as before there was a gather")
        #expect(!agreed(3, 4, 6, 6), "changed between the gather and the import")
        #expect(!agreed(4, 4, 6, 7), "changed between the import and the export")
        #expect(!agreed(nil, 4, 6, 7))
    }

    /// The Mac holding one collection of `collection`'s kind, published by
    /// one pass, and the device core's checks drive.
    private func holding(
        _ collection: EditableCollection, in harness: SyncHarness
    ) async throws -> LampSyncEditableInstallChecks.Device {
        let library = harness.library
        switch collection {
        case .notes:
            try await library.setPersonalVerseNote(reference: 1_001_001, content: "In the beginning.")
        case .highlights:
            _ = try await library.saveHighlightSet(LampHighlightSet(id: "set-1", name: "Psalms", translationID: "KJVs"))
            try await library.saveVerseHighlight(
                translationID: "KJVs", reference: 19_001_001, startOffset: 0, endOffset: 7, setID: "set-1"
            )
            // A theme too, which the set's own row doesn't carry.
            try await library.saveHighlightTheme(LampHighlightTheme(
                setID: "set-1", color: "FFCC00", style: .highlight, name: "Promises"
            ))
        case .writing:
            _ = try await library.savePersonalDevotional(LampDevotional(
                id: "advent", moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Advent", content: "A new writing.", isEditable: true
            ))
        }
        #expect(await harness.controller.sync(library: library), "the pass that publishes it")
        let paths = harness.server.paths.filter { LampSyncFolderLayout.kind(of: $0) == collection.kind }
        let path = try #require(paths.count == 1 ? paths.first : nil, "one \(collection) file: \(paths)")
        let controller = harness.controller!
        return LampSyncEditableInstallChecks.Device(
            path: path,
            store: harness.server.store(at: URL(string: SyncHarness.endpoint)!, credentials: nil)
        ) { @MainActor in
            guard await controller.sync(library: library) else { throw PassFailed() }
            return Set(controller.tookInLastPass)
        }
    }

    private struct PassFailed: Error {}
}
