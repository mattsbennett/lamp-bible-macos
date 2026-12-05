import Foundation
import Testing

/// A sync pass follows each autosave, so it runs while the writer types.
/// What it did on the main thread held keys back: reading and writing the
/// library's sync records, 20 ms and more a pass, and drawing the whole
/// library window again for each word the pass reported, though the window
/// shows none of them. Read rather than driven: what is checked is which
/// thread does the work and which view watches sync, neither of which a
/// pass's outcome shows.
struct SyncOffTheTypingPathTests {
    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/\(path)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func theSyncRecordsAreReadAndWrittenAwayFromTheMainThread() throws {
        let controller = try source("App/LibrarySyncController.swift")
        let reads = controller.components(separatedBy: "LampSyncFileRecords.load(")
        #expect(reads.count == 3, "the records are read \(reads.count - 1) times")
        for before in reads.dropLast() {
            #expect(before.suffix(120).contains("Task.detached {"), "a read of the records is on the main thread")
        }
        let writes = controller.components(separatedBy: ".save(toLibraryAt: recordsRoot")
        #expect(writes.count == 3, "the records are written \(writes.count - 1) times")
        for before in writes.dropLast() {
            #expect(before.suffix(120).contains("Task.detached {"), "a write of the records is on the main thread")
        }
        #expect(!controller.contains("records.save(toLibraryAt: library.rootURL"))
    }

    @Test func theLibraryWindowLeavesWatchingSyncToItsSchedule() throws {
        let root = try source("Library/LibraryRootView.swift")
        let start = try #require(root.range(of: "struct LibraryRootView: View {"))
        let end = try #require(root.range(of: "\n}\n", range: start.upperBound..<root.endIndex))
        let window = root[start.upperBound..<end.lowerBound]
        #expect(!window.contains("syncController"), "the window watches sync again")
        #expect(window.contains(".modifier(LibrarySyncSchedule())"))
        let schedule = try #require(root.range(of: "private struct LibrarySyncSchedule: ViewModifier {"))
        let scheduled = root[schedule.upperBound...]
        for pass in ["syncAutomaticallyIfNeeded", "syncLocalWorkIfAppeared", "syncRemoteChangesIfAny"] {
            #expect(scheduled.contains(pass), "\(pass) is no longer scheduled")
        }
    }
}
