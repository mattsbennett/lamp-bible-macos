import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Work a failed pass left behind goes by itself once the server answers,
/// and a server that keeps failing is asked less and less often.
extension LibrarySyncControllerPassTests {
    /// The server's health and the controller's clock, both moved by hand.
    @MainActor
    private final class Outage {
        let harness: SyncHarness
        private let state = State()
        private var now = Date(timeIntervalSince1970: 100 * 86_400)
        /// Passes started, whatever the provider and wherever they stopped:
        /// each says this first. A Move's own pass doesn't.
        private var started = 0
        /// Every error the settings pane was given, nil where it was cleared.
        private(set) var errors: [String?] = []
        private var watches: Set<AnyCancellable> = []

        final class State: @unchecked Sendable {
            enum Health { case well, unreachable, failsPasses, refusesNotes }
            private let lock = NSLock()
            private var _health = Health.well
            var health: Health {
                get { lock.withLock { _health } }
                set { lock.withLock { _health = newValue } }
            }
        }

        init(_ harness: SyncHarness) {
            self.harness = harness
            harness.defaults.set(true, forKey: "sync.automatic")
            harness.controller.remoteCheckQuiet = -1
            harness.controller.folderProbeSpacing = .infinity
            harness.controller.checkTime = { [unowned self] in now }
            harness.controller.$statusMessage.sink { [unowned self] in
                if $0 == "Preparing sync…" { started += 1 }
            }.store(in: &watches)
            harness.controller.$errorMessage.dropFirst().sink { [unowned self] in errors.append($0) }
                .store(in: &watches)
            hook()
        }

        /// Set again after another harness on this server is torn down.
        private func hook() {
            harness.server.onRequest { [state] request in
                switch state.health {
                case .well: return
                case .unreachable: throw URLError(.cannotConnectToHost)
                // Answers the probe, and fails what every pass reads first.
                case .failsPasses:
                    if request.method != .revision { throw URLError(.badServerResponse) }
                case .refusesNotes:
                    if request.method == .put, request.path == "Notes/notes.lamp" {
                        throw URLError(.networkConnectionLost)
                    }
                }
            }
        }

        func server(_ health: State.Health) { state.health = health }
        func wait(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }

        func write(_ text: String) async throws {
            _ = try await harness.library.setPersonalVerseNote(reference: 43_003_016, content: text)
        }

        func pollLocal() async { _ = await harness.controller.syncLocalWorkIfAppeared(library: harness.library) }
        func pollRemote() async { _ = await harness.controller.syncRemoteChangesIfAny(library: harness.library) }

        /// How many passes `polls` turns of both of a window's checks start.
        func passes(polls: Int = 1) async -> Int {
            let before = started
            for _ in 0..<polls {
                await pollLocal()
                await pollRemote()
            }
            return started - before
        }

        /// How many passes `work` starts.
        func passes(during work: () async -> Void) async -> Int {
            let before = started
            await work()
            return started - before
        }

        /// The note as another Mac on this server reads it.
        func noteElsewhere() async throws -> [String] {
            let other = try SyncHarness(server: harness.server)
            defer {
                other.tearDown()
                hook()
            }
            #expect(await other.controller.sync(library: other.library))
            return try await other.library.verseNotes(reference: 43_003_016).map(\.content)
        }
    }

    private func outage(synced: Bool = true) async throws -> (SyncHarness, Outage) {
        let harness = try SyncHarness()
        let outage = Outage(harness)
        if synced { try #require(await harness.controller.sync(library: harness.library)) }
        return (harness, outage)
    }

    @Test func aNoteWrittenWhileTheServerWasAwayGoesOnceItAnswers() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        outage.server(.unreachable)
        #expect(await outage.passes() == 1, "the edit's own pass, which fails")
        try #require(harness.controller.errorMessage != nil)

        outage.server(.well)
        #expect(await outage.passes(polls: 5) == 1, "one pass, and a quiet library after it")
        #expect(harness.controller.errorMessage == nil)
        #expect(try await outage.noteElsewhere() == ["So loved"])

        try await outage.write("So loved the world")
        #expect(await outage.passes { await outage.pollLocal() } == 1, "an edit goes at once again")
        #expect(try await outage.noteElsewhere() == ["So loved the world"])
    }

    /// Nothing but the probe goes to a server that can't be reached. An edit
    /// made meanwhile is tried, but not at every autosave.
    @Test func aServerThatCannotBeReachedIsOnlyProbed() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.unreachable)
        try await outage.write("So")
        #expect(await outage.passes() == 1)
        let error = try #require(harness.controller.errorMessage)
        let said = outage.errors.count
        for _ in 0..<5 {
            outage.wait(3_600)
            #expect(await outage.passes() == 0)
        }
        #expect(outage.errors.count == said, "and the error stays as it is")

        try await outage.write("So loved")
        #expect(await outage.passes(polls: 3) == 1, "newer work is tried")
        try await outage.write("So loved the")
        #expect(await outage.passes(polls: 3) == 0, "but not at each autosave")
        outage.wait(119)
        #expect(await outage.passes() == 0)
        outage.wait(1)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(outage.errors.dropFirst(said).allSatisfy { $0 == error }, "\(outage.errors)")
    }

    /// A server that answers the probe and fails the pass is tried at once,
    /// then after two minutes, four, and so on up to half an hour.
    @Test func aServerThatFailsEveryPassIsTriedLessAndLessOften() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.failsPasses)
        try await outage.write("So loved")
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        let error = try #require(harness.controller.errorMessage)
        let said = outage.errors.count
        #expect(await outage.passes(polls: 5) == 1, "the server may only have been away")
        for minutes in [2, 4, 8, 16, 30, 30] {
            outage.wait(TimeInterval(minutes * 60 - 1))
            #expect(await outage.passes(polls: 3) == 0, "\(minutes)")
            outage.wait(1)
            #expect(await outage.passes(polls: 3) == 1, "\(minutes)")
        }
        #expect(outage.errors.dropFirst(said).allSatisfy { $0 == error }, "never cleared to be said again")

        outage.server(.well)
        #expect(await outage.passes(polls: 3) == 0)
        outage.wait(-86_400)
        #expect(await outage.passes(polls: 3) == 1, "a clock set back holds nothing up")
        #expect(harness.controller.errorMessage == nil)
        #expect(try await outage.noteElsewhere() == ["So loved"])

        // A later failure starts from the beginning.
        outage.server(.failsPasses)
        try await outage.write("So loved the world")
        #expect(await outage.passes(polls: 3) == 2)
    }

    /// A pass can finish without carrying every file. What it left goes
    /// later by itself, and other edits don't wait for it.
    @Test func aFileThePassCouldNotSendIsTriedAgain() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.refusesNotes)
        try await outage.write("So loved")
        #expect(await outage.passes(polls: 5) == 1)
        try #require(harness.controller.statusMessage?.contains("Notes/notes.lamp") == true)
        try await outage.write("So loved the world")
        #expect(await outage.passes(polls: 5) == 1, "an edit goes at once")

        outage.server(.well)
        outage.wait(119)
        #expect(await outage.passes(polls: 3) == 0)
        outage.wait(1)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(try await outage.noteElsewhere() == ["So loved the world"])
        outage.wait(86_400)
        #expect(await outage.passes { await outage.pollLocal() } == 0, "nothing is left")
    }

    /// The first pass to a server with nothing on it yet. The probe finds no
    /// bundle, which is an answer.
    @Test func aFirstSyncThatFailedIsTriedAgain() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        try await outage.write("So loved")
        outage.server(.unreachable)
        #expect(await outage.passes() == 1)
        try #require(harness.server.paths.isEmpty)
        outage.server(.well)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    @Test func withAutomaticSyncOffAFailedPassIsLeftAlone() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        harness.defaults.set(false, forKey: "sync.automatic")
        outage.server(.unreachable)
        try await outage.write("So loved")
        #expect(await !harness.controller.sync(library: harness.library))
        outage.server(.well)
        for _ in 0..<3 {
            outage.wait(3_600)
            #expect(await outage.passes() == 0)
        }
        harness.defaults.set(true, forKey: "sync.automatic")
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// Edited while a pass runs, with a sync asked for that it refuses. The
    /// queued pass carries the edit, or leaves it owed.
    @Test(arguments: [false, true])
    func aSyncRefusedWhileAPassRunsLeavesItsWorkToBeSent(fails: Bool) async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let count = Counter()
        try await outage.write("So")
        harness.server.onRequest { request in
            guard request.method == .list, request.path == "Notes" else { return }
            let pass = count.next()
            if pass == 1 {
                try await outage.write("So loved")
                #expect(await !harness.controller.sync(library: harness.library), "refused, and queued")
            } else if fails {
                throw URLError(.networkConnectionLost)
            }
        }
        #expect(await outage.passes { await outage.pollLocal() } == 2, "the pass and the queued one")
        #expect((harness.controller.errorMessage != nil) == fails)
        harness.server.onRequest(nil)
        #expect(await outage.passes(polls: 3) == (fails ? 1 : 0))
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    @Test func anEditMadeDuringARetryIsNewWork() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.unreachable)
        try await outage.write("So")
        #expect(await outage.passes() == 1)
        harness.server.onRequest(nil)
        let count = Counter()
        harness.server.onRequest { request in
            guard request.method == .put, request.path == LampSyncFolderLayout.bundlePath, count.next() == 1
            else { return }
            try await outage.write("So loved")
        }
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(await outage.passes { await outage.pollLocal() } == 1, "work the retry hadn't carried")
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// Two windows check at the same moment. One pass is started, not one
    /// and another queued behind it.
    @Test func twoWindowsStartOnePass() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.failsPasses)
        try await outage.write("So loved")
        #expect(await outage.passes {
            async let one: Void = outage.pollLocal()
            async let two: Void = outage.pollLocal()
            _ = await (one, two)
        } == 1)
        #expect(await outage.passes {
            async let one: Void = outage.pollRemote()
            async let two: Void = outage.pollRemote()
            _ = await (one, two)
        } == 1)
    }

    /// What needs the person shows its error and keeps it, and goes on by
    /// itself once they have put it right.
    @Test func aPasswordThatCannotBeReadKeepsItsErrorUntilItCan() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        harness.passwords.unreadable = true
        try await outage.write("So loved")
        #expect(await outage.passes() == 1)
        let error = try #require(harness.controller.errorMessage)
        let said = outage.errors.count
        outage.wait(86_400)
        #expect(await outage.passes(polls: 5) == 0)
        #expect(outage.errors.count == said && harness.controller.errorMessage == error)
        harness.passwords.unreadable = false
        #expect(await outage.passes(polls: 3) == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    @Test func aLockedDestinationKeepsItsErrorAndChangingTheAccountTriesAtOnce() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        #expect(await harness.controller.sync(library: harness.library))
        try #require(harness.controller.destinationIsLocked)
        // Not through the setter, which refuses to leave the locked account.
        harness.defaults.set("other", forKey: "sync.webdav.username")
        try await outage.write("So loved")
        #expect(await outage.passes(polls: 3) == 2)
        let error = try #require(harness.controller.errorMessage)
        #expect(error.contains("a different account"), "\(error)")
        let said = outage.errors.count
        outage.wait(120)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(outage.errors.dropFirst(said).allSatisfy { $0 == error })
        harness.controller.username = SyncHarness.username
        #expect(await outage.passes(polls: 3) == 1, "another destination isn't made to wait")
        #expect(harness.controller.errorMessage == nil)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A library waiting for the Move starts nothing by itself until it is
    /// moved: by this Mac, whose own pass settles it, or by another.
    @Test(arguments: [false, true])
    func aLibraryWaitingForTheMoveIsNotTriedAgain(movedElsewhere: Bool) async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        try await outage.write("So loved")
        #expect(await outage.passes() == 1)
        try #require(harness.controller.moveOffer == .migrate)
        for _ in 0..<3 {
            outage.wait(86_400)
            #expect(await outage.passes(polls: 3) == 0)
        }
        if movedElsewhere {
            let other = try SyncHarness(server: harness.server)
            defer { other.tearDown() }
            _ = await other.controller.sync(library: other.library)
            try #require(await other.controller.move(library: other.library))
            #expect(await outage.passes { await outage.pollRemote() } == 1)
            #expect(harness.controller.moveOffer == nil)
        } else {
            try #require(await harness.controller.move(library: harness.library))
            await harness.controller.passAfterMove?.value
            for _ in 0..<3 {
                #expect(await outage.passes { await outage.pollRemote() } == 0, "the move's own pass carried it")
            }
        }
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// The library moved and the pass after it failed: that pass is owed.
    @Test func aPassThatFailsAfterTheMoveIsTriedAgain() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        try await outage.write("So loved")
        #expect(await outage.passes() == 1)
        harness.server.onRequest { request in
            if request.method == .list, request.path == "Notes" { throw URLError(.networkConnectionLost) }
        }
        #expect(await !harness.controller.move(library: harness.library))
        try #require(harness.controller.moveOffer == nil)
        await harness.controller.passAfterMove?.value
        harness.server.onRequest(nil)
        // The remote check alone: the move brings settings in, which the
        // local check would take for work of this Mac's.
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A sync asked for during a hand install waits for it, then runs.
    @Test func aSyncAskedForDuringAnInstallThatThenFailsIsTriedAgain() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let library = harness.library, controller = try #require(harness.controller)
        outage.server(.unreachable)
        try await outage.write("So loved")
        async let adopted = controller.makeInstalledModulesEditable(library: library)
        while !controller.isPassRunning { await Task.yield() }
        #expect(await !controller.sync(library: library))
        _ = await adopted
        outage.server(.well)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A folder has no server to probe: one that can't be read is asked for
    /// its bundle, and the same spacing holds.
    @Test func aFolderThatCouldNotBeReadIsTriedAgain() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let folder = harness.root.appendingPathComponent("iCloud Lamp", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func allow(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        defer { try? allow(0o755) }
        harness.defaults.set(
            try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
            forKey: "sync.folderBookmark"
        )
        harness.defaults.set(LibrarySyncController.Provider.folder.rawValue, forKey: "sync.provider")
        let outage = Outage(harness)
        #expect(await harness.controller.sync(library: harness.library), "\(harness.controller.errorMessage ?? "")")
        let notes = folder.appendingPathComponent("Notes/notes.lamp")
        let before = try Data(contentsOf: notes)

        try allow(0o000)
        try await outage.write("So loved")
        let tried = await outage.passes(polls: 5)
        #expect((1...2).contains(tried), "\(tried)")
        #expect(harness.controller.errorMessage != nil)
        #expect(await outage.passes(polls: 5) == 0)

        try allow(0o755)
        outage.wait(120)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        #expect(try Data(contentsOf: notes) != before)
        #expect(harness.server.requests.isEmpty)
    }
}
