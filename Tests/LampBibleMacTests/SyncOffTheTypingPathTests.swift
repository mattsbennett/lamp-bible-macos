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
        // Every write goes through one function, which writes away from the
        // main thread and holds quitting until the write is done.
        #expect(controller.components(separatedBy: ".save(toLibraryAt:").count == 2, "the records are written elsewhere")
        #expect(controller.components(separatedBy: "await saveRecords(records,").count == 3)
        let save = try #require(controller.range(of: "private func saveRecords("))
        let body = controller[save.upperBound...].prefix(500)
        #expect(body.contains("LampPendingWrites.shared.beginLasting()"), "a quit can land in the middle of a write")
        #expect(body.contains("defer { LampPendingWrites.shared.endLasting() }"))
        let detached = try #require(body.range(of: "Task.detached {"))
        #expect(body[detached.upperBound...].prefix(120).contains(".save(toLibraryAt:"), "the records are written on the main thread")
    }

    /// Quitting gives up on a write after five seconds, but not on a
    /// lasting one such as the records.
    @Test func quittingWaitsOutAlastingWrite() throws {
        let app = try source("App/LampBibleMacApp.swift")
        let deadline = try #require(app.range(of: "DispatchQueue.main.asyncAfter(deadline: .now() + 5)"))
        let given = app[deadline.upperBound...].prefix(300)
        #expect(given.contains("LampPendingWrites.shared.giveUp(butWaitForLasting:"))
        #expect(!given.contains("cancelQuietHandler"))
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
