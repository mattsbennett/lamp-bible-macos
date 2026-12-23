import Foundation
import LampBibleMacSupport
import Testing

/// A sync pass follows each autosave, so it runs while the writer types.
/// What it did on the main thread held keys back: reading and writing the
/// library's sync records, 20 ms and more a pass, and drawing the whole
/// library window again for each word the pass reported, though the window
/// shows none of them. Read rather than driven: what is checked is which
/// thread does the work and which view watches sync, neither of which a
/// pass's outcome shows.
struct SyncOffTheTypingPathTests {
    private func source(_ path: String, in target: String = "LampBibleMac") throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/\(target)/\(path)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Core's pass, beside this repo, which the controller hands the
    /// library to.
    private func corePass() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lamp-bible-core/Sources/LampCore/LampSyncLibraryPass.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Across the controller and the pass it hands the library to (core's
    /// `LampSyncLibraryPass`), each on the main actor.
    @Test func theSyncRecordsAreReadAndWrittenAwayFromTheMainThread() throws {
        let controller = try source("App/LibrarySyncController.swift")
        let pass = try corePass()
        // The pass uses `readIfPresent` because only a readable history can
        // establish a new path, and a missing one isn't a failure to read.
        // The controller uses `load`.
        let reads = [controller, pass].flatMap { source in
            ["LampSyncFileRecords.load(", "LampSyncFileRecords.readIfAvailable(", "LampSyncFileRecords.readIfPresent("].flatMap {
                source.components(separatedBy: $0).dropLast()
            }
        }
        #expect(reads.count == 2, "the records are read \(reads.count) times")
        for before in reads {
            #expect(before.suffix(120).contains("Task.detached {"), "a read of the records is on the main thread")
        }
        // Every write goes through one function, which writes away from the
        // main thread and holds quitting until the write is done.
        #expect(!controller.contains(".save(toLibraryAt:"), "the controller writes the records itself")
        #expect(pass.components(separatedBy: ".save(toLibraryAt:").count == 2, "the records are written elsewhere")
        #expect(pass.components(separatedBy: "await Self.saveRecords(records,").count == 3)
        let save = try #require(pass.range(of: "private static func saveRecords("))
        let body = pass[save.upperBound...].prefix(500)
        #expect(body.contains("hold.begin()"), "a quit can land in the middle of a write")
        #expect(body.contains("defer { hold.end() }"))
        // And the hold core is handed is the one quitting waits for.
        let handed = try #require(controller.range(of: "holdWhileSavingRecords: .init("))
        let hold = controller[handed.upperBound...].prefix(200)
        #expect(hold.contains("begin: { LampPendingWrites.shared.beginLasting() }"))
        #expect(hold.contains("end: { LampPendingWrites.shared.endLasting() }"))
        let detached = try #require(body.range(of: "Task.detached {"))
        #expect(body[detached.upperBound...].prefix(120).contains(".save(toLibraryAt:"), "the records are written on the main thread")
    }

    /// Quitting gives up on a write after five seconds, but not on a
    /// lasting one such as the records.
    @Test @MainActor func quittingWaitsOutAlastingWrite() throws {
        #expect(LampPendingWrites().patience == 5)
        let app = try source("App/LampBibleMacApp.swift")
        let deadline = try #require(app.range(of: "DispatchQueue.main.asyncAfter(deadline: .now() + LampPendingWrites.shared.patience)"))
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
