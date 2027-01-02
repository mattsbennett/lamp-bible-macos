import AppKit
import Combine
import Foundation
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import os
import SwiftUI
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
            enum Health { case well, unreachable, failsPasses, refusesNotes, refusesProbes, garblesProbes, dropsProbes }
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
        func hook() {
            harness.server.onRequest { [state] request in
                switch state.health {
                case .well: return
                case .unreachable: throw URLError(.cannotConnectToHost)
                // Answers the probe, and fails what every pass reads first.
                case .failsPasses:
                    if request.method != .revision { throw URLError(.badServerResponse) }
                // As a server that doesn't implement HEAD does.
                case .refusesProbes:
                    if request.method == .revision { throw LampWebDAVStorage.StorageError.httpStatus(501) }
                // As one whose answer to HEAD can't be read.
                case .garblesProbes:
                    if request.method == .revision { throw URLError(.cannotParseResponse) }
                // As one behind a proxy that lets HEAD through to nobody.
                case .dropsProbes:
                    if request.method == .revision { throw URLError(.timedOut) }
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

    private struct FirstSyncFailed: Error { let reason: String? }

    private func outage(on given: SyncHarness? = nil, synced: Bool = true) async throws -> (SyncHarness, Outage) {
        let harness = try given ?? SyncHarness()
        let outage = Outage(harness)
        if synced, await !harness.controller.sync(library: harness.library) {
            harness.tearDown()
            throw FirstSyncFailed(reason: harness.controller.errorMessage)
        }
        return (harness, outage)
    }

    /// The caller has no harness to tear down when setting up fails.
    @Test func aFailedSetupLeavesNoLibraryBehind() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.passwords.unreadable = true
        await #expect(throws: FirstSyncFailed.self) { try await outage(on: harness) }
        #expect(!FileManager.default.fileExists(atPath: harness.root.path))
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

    /// Another Mac's notes are gone from the server whenever they are read,
    /// and listed again after. Nothing failed, and the edit here is still to go.
    @Test func aFileGoneWhenItIsReadOwesAPass() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let other = try SyncHarness(server: harness.server), server = harness.server, path = "Notes/notes.lamp"
        defer { other.tearDown() }
        try await outage.write("So loved")
        #expect(await outage.passes() == 1)
        _ = try await other.library.setPersonalVerseNote(reference: 43_003_017, content: "Theirs")
        #expect(await other.controller.sync(library: other.library))
        let theirs = try #require(server.data(at: path))
        server.onRequest { request in
            if request.path == path, [.get, .streamedGet].contains(request.method) { server.remove(path) }
            else if server.data(at: path) == nil { server.put(theirs, at: path) }
        }
        try await outage.write("So loved the world")
        // What a pass takes in reads as local work once.
        #expect(await 1...2 ~= outage.passes(polls: 5))
        #expect(harness.controller.errorMessage == nil && harness.controller.failures.isEmpty)
        #expect(server.data(at: path) ?? theirs == theirs)

        outage.hook()
        server.put(theirs, at: path)
        outage.wait(119)
        #expect(await outage.passes(polls: 3) == 0)
        outage.wait(1)
        #expect(await 1...2 ~= outage.passes(polls: 3))
        #expect(try await outage.noteElsewhere() == ["So loved the world"])
        outage.wait(86_400)
        #expect(await outage.passes { await outage.pollLocal() } == 0, "nothing is left")
    }

    /// A server that goes on answering with an old copy keeps a file back.
    /// It is asked again by itself, less and less often.
    @Test func anOutOfDateAnswerIsAskedForAgainButNotForEver() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let path = "Writing/writing.lamp"
        func save(_ id: String, _ text: String) async throws {
            try await harness.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: LampPersonalModule.writing.id, moduleName: "My Writing", title: id, content: text
            ))
        }
        try await save("lent", "First")
        #expect(await outage.passes() == 1)
        let old = LampSyncRemoteFile(
            data: try #require(harness.server.data(at: path)), revision: try #require(harness.server.revision(at: path))
        )
        try await save("lent", "Second")
        #expect(await outage.passes() == 1)
        let revision = harness.server.revision(at: path)

        harness.server.answer(path, with: old)
        try await save("lent", "![Sun](lamp-media://other/sun.png)")
        try await save("fine", "Fine")
        #expect(await outage.passes(polls: 5) == 1)
        for spacing in [120.0, 240, 480] {
            outage.wait(spacing - 1)
            #expect(await outage.passes(polls: 3) == 0)
            outage.wait(1)
            #expect(await outage.passes(polls: 3) == 1)
        }
        #expect(harness.server.revision(at: path) == revision)

        harness.server.answer(path, with: nil)
        outage.wait(960)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(harness.server.revision(at: path) != revision)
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

    /// Two windows check at once. One pass is started, not one and another
    /// queued behind it.
    @Test func twoWindowsStartOnePass() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        // Neither pass is running as the two begin: each stops first at its own read of
        // the library, which only a later turn of the main actor answers. The pass
        // one starts then asks nothing until the other has been turned away.
        let requests = Counter()
        let (oneTurnedAway, turnedAway) = AsyncStream.makeStream(of: Void.self)
        harness.server.onRequest { _ in
            if requests.next() == 1 { for await _ in oneTurnedAway { break } }
            throw URLError(.badServerResponse)
        }
        #expect(await outage.passes {
            let windows = (0..<2).map { _ in
                Task { @MainActor in
                    await outage.pollLocal()
                    turnedAway.yield()
                }
            }
            for window in windows { await window.value }
        } == 1)
        try #require(harness.controller.errorMessage != nil)

        // Both windows' probes are out before either is answered.
        let probes = Counter()
        let (bothAsked, second) = AsyncStream.makeStream(of: Void.self)
        let other = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        harness.server.onRequest { request in
            guard request.method == .revision else { throw URLError(.badServerResponse) }
            switch probes.next() {
            case 1:
                other.withLock { $0 = Task { await outage.pollRemote() } }
                for await _ in bothAsked { break }
            case 2: second.yield()
            default: break
            }
        }
        #expect(await outage.passes {
            await outage.pollRemote()
            await other.withLock { $0 }?.value
        } == 1)
        #expect(probes.next() == 3, "each window asked once")
    }

    /// So is one retry of what a pass that finished left, though each window
    /// reads the plans before it starts one.
    @Test func twoWindowsMakeOneRetry() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        outage.server(.refusesNotes)
        try await outage.write("So loved")
        #expect(await outage.passes(polls: 2) == 1)
        outage.wait(120)
        let probes = Counter()
        let (bothAsked, second) = AsyncStream.makeStream(of: Void.self)
        let other = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        harness.server.onRequest { request in
            if request.method == .put, request.path == "Notes/notes.lamp" { throw URLError(.networkConnectionLost) }
            guard request.method == .revision else { return }
            switch probes.next() {
            case 1:
                other.withLock { $0 = Task { await outage.pollRemote() } }
                for await _ in bothAsked { break }
            case 2: second.yield()
            default: break
            }
        }
        #expect(await outage.passes {
            await outage.pollRemote()
            await other.withLock { $0 }?.value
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
        outage.wait(1_799)
        #expect(await outage.passes(polls: 5) == 0)
        outage.wait(1)
        #expect(await outage.passes(polls: 5) == 1, "half an hour on")
        #expect(outage.errors.dropFirst(said).allSatisfy { $0 == error })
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

    /// A server that refuses every probe can't say that another Mac moved the
    /// library, so a pass looks, half an hour apart. It never moves it itself.
    @Test(arguments: [false, true])
    func aMoveIsLookedForWhereEveryProbeFails(movedElsewhere: Bool) async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        try await outage.write("So loved")
        #expect(await outage.passes() == 1)
        try #require(harness.controller.moveOffer == .migrate)
        if movedElsewhere {
            let other = try SyncHarness(server: harness.server)
            defer { other.tearDown() }
            _ = await other.controller.sync(library: other.library)
            try #require(await other.controller.move(library: other.library))
        }
        outage.hook()
        var offers: [LampSyncMoveOffer?] = []
        let watch = harness.controller.$moveOffer.dropFirst().sink { offers.append($0) }
        defer { watch.cancel() }
        let before = harness.server.paths.map { harness.server.revision(at: $0) }
        outage.server(.refusesProbes)
        outage.wait(1_799)
        #expect(await outage.passes(polls: 5) == 0)
        outage.wait(1)
        // What the pass took in from the other Mac can have the local check start another.
        #expect(await outage.passes { for _ in 0..<5 { await outage.pollRemote() } } == 1, "half an hour on")
        #expect(harness.controller.moveOffer == (movedElsewhere ? nil : .migrate))
        guard !movedElsewhere else {
            outage.server(.well)
            #expect(try await outage.noteElsewhere() == ["So loved"])
            return
        }
        for _ in 0..<2 {
            outage.wait(1_800)
            #expect(await outage.passes(polls: 5) == 1)
        }
        #expect(harness.server.paths.map { harness.server.revision(at: $0) } == before, "nothing was written")
        #expect(offers.isEmpty, "it is offered as it was, not again")
        outage.server(.well)
        #expect(await harness.controller.move(library: harness.library), "\(harness.controller.errorMessage ?? "")")
    }

    /// The library moved and the pass after it failed: that pass is owed,
    /// with what it began with and from when it failed, not the pass from
    /// long before that found the library waiting.
    @Test func aPassThatFailsAfterTheMoveIsTriedAgain() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        try await outage.write("So")
        #expect(await outage.passes() == 1)
        harness.controller.remoteCheckQuiet = 15
        outage.wait(3_600)
        try await outage.write("So loved")
        harness.server.onRequest { request in
            if request.method == .list, request.path == "Notes" { throw URLError(.networkConnectionLost) }
        }
        #expect(await !harness.controller.move(library: harness.library))
        try #require(harness.controller.moveOffer == nil)
        await harness.controller.passAfterMove?.value
        harness.server.onRequest(nil)
        #expect(await outage.passes { await outage.pollLocal() } == 0, "the failed pass had this work")
        #expect(await outage.passes { await outage.pollRemote() } == 0, "the server is given time")
        outage.wait(15)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    enum Elsewhere: CaseIterable { case provider, address, account }

    /// A library waiting for the Move at one destination says nothing about
    /// the next: not in Settings, and not to a pass owed there.
    @Test(arguments: Elsewhere.allCases)
    func aMoveOfferStaysWithItsDestination(change: Elsewhere) async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        #expect(await !harness.controller.sync(library: harness.library))
        try #require(harness.controller.moveOffer == .migrate)
        harness.controller.syncsWorkspaceFiles.toggle()
        #expect(harness.controller.moveOffer == .migrate, "the same destination")
        switch change {
        case .provider: harness.controller.provider = .off
        case .address: harness.controller.endpoint = "https://elsewhere.invalid/dav/"
        case .account: harness.controller.username = "other"
        }
        #expect(harness.controller.moveOffer == nil)
        #expect(await !harness.controller.move(library: harness.library), "nothing to accept")
        _ = outage
    }

    /// An old folder with no bundle, waiting for the Move. Then an empty
    /// server, which has no bundle either, and fails the first pass.
    @Test func aNewDestinationIsTriedAgainWhateverTheLastOneWaitedFor() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        let folder = try syncFolder(in: harness)
        let settings = folder.appendingPathComponent("UserData/user-settings.db")
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("settings".utf8).write(to: settings)
        #expect(await !harness.controller.sync(library: harness.library))
        try #require(harness.controller.moveOffer == .join)

        try await outage.write("So loved")
        harness.controller.provider = .webDAV
        outage.server(.unreachable)
        #expect(await !harness.controller.sync(library: harness.library))
        outage.server(.well)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// Pointed elsewhere while a pass is running. What that pass finds, and
    /// what it carried, belong to the destination it was made for.
    @Test func aPassForTheLastDestinationOffersNoMoveAtTheNext() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        harness.server.onRequest { request in
            guard request.method == .prefixGet else { return }
            await MainActor.run { harness.signIn(at: "https://elsewhere.invalid/dav/") }
        }
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(harness.controller.moveOffer == nil)
        harness.server.onRequest(nil)
        #expect(await outage.passes { await outage.pollRemote() } == 1, "the next one is asked for itself")
        #expect(harness.controller.moveOffer == .migrate)
    }

    @Test func aPassForTheLastDestinationSettlesNothingAtTheNext() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        let elsewhere = "https://elsewhere.invalid/dav/"
        harness.duringThePass { harness.signIn(at: elsewhere) }
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        let before = harness.server.connections.count
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        // A pass can connect again afterwards, for its offloads.
        #expect(Set(harness.server.connections.dropFirst(before).map(\.url.absoluteString)) == [elsewhere])
    }

    /// Owed at the last destination, a pass makes the next one wait for
    /// nothing: neither the same work nor a probe that can't be answered.
    @Test(arguments: [false, true])
    func aPassOwedElsewhereHoldsNothingBack(refusesProbes: Bool) async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        outage.server(.failsPasses)
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        try #require(harness.controller.errorMessage != nil)
        outage.server(refusesProbes ? .refusesProbes : .well)
        func poll() async { if refusesProbes { await outage.pollRemote() } else { await outage.pollLocal() } }
        #expect(await outage.passes { await poll() } == 0, "the same destination")
        harness.signIn(at: "https://elsewhere.invalid/dav/")
        #expect(await outage.passes { await poll() } == 1)
        #expect(harness.controller.errorMessage == nil)
    }

    /// The Mac's clock set back a day, with the wait after a pass as it is
    /// in the app. Neither an owed pass nor a look at the folders is held
    /// until the clock catches up.
    @Test func aClockSetBackHoldsNoCheckUp() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        harness.controller.remoteCheckQuiet = 15
        let before = harness.server.revision(at: "Notes/notes.lamp")
        try await outage.write("So loved")
        outage.server(.unreachable)
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        outage.server(.well)
        outage.wait(14)
        #expect(await outage.passes { await outage.pollRemote() } == 0, "the server is given time")
        outage.wait(-86_400)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        // Not read by another Mac here, whose own files would be work.
        #expect(harness.server.revision(at: "Notes/notes.lamp") != before)

        harness.controller.folderProbeSpacing = 120
        outage.wait(3_600)
        #expect(await outage.passes(polls: 3) == 0, "nothing to do, and the folders just looked at")
        harness.server.remove("Notes/notes.lamp")
        #expect(await outage.passes { await outage.pollRemote() } == 0)
        outage.wait(-86_400)
        #expect(await outage.passes { await outage.pollRemote() } == 1, "a file gone from a folder")
        harness.server.remove("Notes/notes.lamp")
        outage.wait(120)
        #expect(await outage.passes(polls: 3) == 0, "the same work, acted on just now")
        outage.wait(-86_400)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
    }

    private enum ProbeFault: CaseIterable { case refused, garbled, dropped }

    /// A server can refuse the probe for good, garble its answer or never
    /// give one, and still allow a pass. The owed pass is tried at the
    /// longest spacing.
    @Test(arguments: ProbeFault.allCases)
    private func aServerThatRefusesTheProbeIsStillTriedAgain(_ fault: ProbeFault) async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        outage.server(.unreachable)
        #expect(await outage.passes() == 1)
        switch fault {
        case .refused: outage.server(.refusesProbes)
        case .garbled: outage.server(.garblesProbes)
        case .dropped: outage.server(.dropsProbes)
        }
        #expect(await outage.passes(polls: 5) == 0)
        outage.wait(1_799)
        #expect(await outage.passes(polls: 5) == 0)
        outage.wait(1)
        #expect(await outage.passes(polls: 5) == 1)
        #expect(harness.controller.errorMessage == nil)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// Points a harness at a sync folder of its own.
    private func syncFolder(in harness: SyncHarness) throws -> URL {
        let folder = harness.root.appendingPathComponent("iCloud Lamp", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        harness.defaults.set(
            try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
            forKey: "sync.folderBookmark"
        )
        harness.controller.provider = .folder
        return folder
    }

    /// The bundle came before the notes file it names. The wait is no error
    /// and owes another pass, and Settings speaks of it once it has lasted.
    @Test func notesWaitingForAnotherDevicesAreSaidOnlyAfterAnHour() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        let folder = try syncFolder(in: harness)
        let start: Int64 = 1_900_000_000_000, hour: Int64 = 3_600_000
        func sync(at time: Int64) async -> Bool {
            await LampLibrary.$fixedMilliseconds.withValue(time) { await controller.sync(library: harness.library) }
        }
        func write(_ text: String, at time: Int64) async throws {
            _ = try await LampLibrary.$fixedMilliseconds.withValue(time) {
                try await harness.library.setPersonalVerseNote(reference: 1_001_001, content: text)
            }
        }
        try await write("Light", at: start)
        #expect(await sync(at: start + 1))
        #expect(await sync(at: start + 2))
        let notes = folder.appendingPathComponent("Notes/notes.lamp"), agreed = try Data(contentsOf: notes)
        let theirs = LampSyncDirectoryStore.revision(forDigest: LampSyncContentRevision.digest(for: Data("theirs".utf8)))
        _ = try await LampSyncSettingsStore.update(in: LampSyncDirectoryStore(root: folder)) { bundle in
            bundle.manifest = try bundle.manifest.recordingWrite("Notes/notes.lamp", revision: theirs, replacing: nil, at: start + 3)
        }
        try await write("Light, and more", at: start + 4)

        let text = "A newer copy of your notes is still coming from another device. "
            + "Your changes here are kept, and will be sent once it arrives. Opening Lamp on the other device can help."
        for (time, said) in [(start + 5, nil), (start + 5 + hour - 1, nil), (start + 5 + hour, text)] as [(Int64, String?)] {
            #expect(await sync(at: time))
            #expect(controller.lateCopies == said)
            #expect(controller.errorMessage == nil && controller.failures.isEmpty && controller.waitingWritings.isEmpty)
            #expect(try Data(contentsOf: notes) == agreed)
        }
        func height(_ text: String?) -> CGFloat {
            NSHostingView(rootView: LateCopiesRow(text: text).frame(width: 400)).fittingSize.height
        }
        #expect(height(nil) == 0 && height(text) > 0)

        // The line speaks of what one folder has.
        controller.provider = .off
        #expect(controller.lateCopies == nil)
        controller.provider = .folder
        #expect(await sync(at: start + 6 + 24 * hour))
        #expect(try Data(contentsOf: notes) == agreed && controller.lateCopies == text)
        #expect(await sync(at: start + 6 + 24 * hour + 120_000))
        #expect(controller.lateCopies == nil)
        #expect(try Data(contentsOf: notes) != agreed)
    }

    /// An older copy of theirs, with a note this Mac hadn't, is merged while
    /// the newest is late. What is open is read again then, and not at each
    /// retry, which merges the same. Where nothing is `edited` here the older
    /// copy only comes down, and hasn't this Mac's own note. Once sync is
    /// pointed elsewhere, the next pass says what it merged as the first did.
    @Test(arguments: [true, false]) func aNoteMergedWhileAnotherCopyIsLateRefreshesTheScreensOnce(edited: Bool) async throws {
        let mac = try SyncHarness(), other = try SyncHarness()
        defer { mac.tearDown(); other.tearDown() }
        let here = try syncFolder(in: mac), theirs = try syncFolder(in: other)
        var now = Date(timeIntervalSince1970: 100 * 86_400)
        mac.controller.checkTime = { now }
        mac.controller.folderProbeSpacing = .infinity
        func run(_ harness: SyncHarness, at time: Int64) async -> Bool {
            await LampLibrary.$fixedMilliseconds.withValue(time) { await harness.controller.sync(library: harness.library) }
        }
        func write(_ text: String, _ verse: Int, in harness: SyncHarness, at time: Int64) async throws {
            _ = try await LampLibrary.$fixedMilliseconds.withValue(time) {
                try await harness.library.setPersonalVerseNote(reference: 1_001_000 + verse, content: text)
            }
        }
        func bring(_ path: String) throws {
            let to = here.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: theirs.appendingPathComponent(path)).write(to: to)
        }
        let notes = "Notes/notes.lamp", start: Int64 = 1_900_000_000_000
        try await write("Agreed", 1, in: other, at: start)
        #expect(await run(other, at: start + 1))
        for path in try FileManager.default.subpathsOfDirectory(atPath: theirs.path)
        where try theirs.appendingPathComponent(path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            try bring(path)
        }
        for time in [start + 2, start + 3] { #expect(await run(mac, at: time)) }
        try await write("Theirs", 2, in: other, at: start + 4)
        #expect(await run(other, at: start + 5))
        let older = try Data(contentsOf: theirs.appendingPathComponent(notes))
        try await write("Later", 3, in: other, at: start + 6)
        #expect(await run(other, at: start + 7))
        if !edited {
            try await write("Mine", 4, in: mac, at: start + 6)
            #expect(await run(mac, at: start + 7))
        }
        try bring(LampSyncFolderLayout.bundlePath)
        if edited { try await write("Mine", 4, in: mac, at: start + 8) }

        // The copy agreed on brings nothing, merged or with nothing edited.
        let before = mac.controller.libraryChanges
        #expect(await run(mac, at: start + 8))
        let changes = mac.controller.libraryChanges
        #expect(changes == before)
        try older.write(to: here.appendingPathComponent(notes))
        for time in [start + 9, start + 10, start + 11] {
            #expect(await run(mac, at: time))
            #expect(try await Set(mac.library.verseNotes().map(\.content)) == ["Agreed", "Theirs", "Mine"])
            #expect(mac.controller.libraryChanges == changes + 1)
            #expect(try Data(contentsOf: here.appendingPathComponent(notes)) == older)
        }
        mac.controller.provider = .off
        mac.controller.provider = .folder
        for time in [start + 12, start + 13] {
            #expect(await run(mac, at: time))
            #expect(mac.controller.libraryChanges == changes + 2)
        }

        // The window's own check makes the retries, and has the page read
        // again only by the one that finds the newest.
        mac.defaults.set(true, forKey: "sync.automatic")
        mac.controller.remoteCheckQuiet = -1
        var started = 0
        let watch = mac.controller.$statusMessage.sink { if $0 == "Preparing sync…" { started += 1 } }
        defer { watch.cancel() }
        func looks(at time: Int64) async -> Bool {
            await LampLibrary.$fixedMilliseconds.withValue(time) {
                await mac.controller.syncRemoteChangesIfAny(library: mac.library)
            }
        }
        for (wait, passes) in [(0, 0), (120, 1), (0, 1), (240, 2), (0, 2)] as [(TimeInterval, Int)] {
            now += wait
            #expect(await !looks(at: start + 14))
            #expect(started == passes)
        }
        try bring(notes)
        now += 480
        #expect(await looks(at: start + 15))
        #expect(started == 3)
        #expect(try await Set(mac.library.verseNotes().map(\.content)) == ["Agreed", "Theirs", "Later", "Mine"])
    }

    /// Conflict versions of the bundle, as iCloud keeps them.
    private final class BundleVersions: @unchecked Sendable {
        private let lock = NSLock()
        private var versions: [URL] = []
        /// Whether resolving them works.
        var resolves = true

        func add(_ url: URL) { lock.withLock { versions.append(url) } }
        var count: Int { lock.withLock { versions.count } }

        var seam: LampSyncDirectoryStore.ConflictVersions {
            .init(
                unresolved: { [self] file in
                    guard file.lastPathComponent == LampSyncFolderLayout.bundlePath else { return [] }
                    return lock.withLock { versions }
                },
                resolve: { [self] _, resolved in
                    lock.withLock { if resolves { versions.removeAll(where: resolved.contains) } }
                }
            )
        }
    }

    /// iCloud delivered two versions of the bundle. The probe can name no
    /// revision for it, and a pass merges them: an owed one, under its own
    /// spacing, or one started for them.
    @Test(.enabled(if: geteuid() != 0, "root is not refused by permission bits"), arguments: [false, true])
    func aBundleICloudHoldsTwiceIsMergedByAPass(owed: Bool) async throws {
        let versions = BundleVersions()
        let harness = try SyncHarness(makeFolderStore: {
            LampSyncDirectoryStore(root: $0, conflictVersions: versions.seam)
        })
        defer { harness.tearDown() }
        let folder = try syncFolder(in: harness)
        let (_, outage) = try await outage(on: harness)
        let bundle = folder.appendingPathComponent(LampSyncFolderLayout.bundlePath)
        let theirs = harness.root.appendingPathComponent("theirs")
        try FileManager.default.copyItem(at: bundle, to: theirs)
        let notes = folder.appendingPathComponent("Notes/notes.lamp")
        let before = try Data(contentsOf: notes)

        if owed {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            try await outage.write("So loved")
            #expect(await outage.passes { await outage.pollLocal() } == 1)
            try #require(harness.controller.errorMessage != nil)
        }
        versions.add(theirs)
        #expect(await outage.passes(polls: 3) == 1)
        #expect(versions.count == 0)
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        if owed { #expect(try Data(contentsOf: notes) != before) }

        // One that can't be discarded stops every pass, since none runs beside
        // it. It is tried again at once, then under the spacing, not at every
        // probe.
        versions.resolves = false
        versions.add(theirs)
        #expect(await outage.passes(polls: 5) == 2)
        outage.wait(1_800)
        #expect(await outage.passes(polls: 5) == 1)
        #expect(harness.controller.errorMessage
            == LampSyncLibraryPass.PassError.mergingCopies(combined: false).errorDescription)
        harness.controller.provider = .webDAV
        harness.controller.provider = .folder
        #expect(await outage.passes { await outage.pollRemote() } == 1, "a new destination's conflict doesn't wait for the last one's")
    }

    /// A probe answered before a pass failed says nothing of the server
    /// after it. Only a later answer starts the owed pass.
    @Test func aProbeOvertakenByAPassStartsNone() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        try await outage.write("So loved")
        let requests = Counter()
        harness.server.onRequest { _ in
            guard requests.next() == 1 else { throw URLError(.badServerResponse) }
            // Another window's pass starts and fails while the probe is out.
            _ = await harness.controller.sync(library: harness.library)
        }
        #expect(await outage.passes { await outage.pollRemote() } == 1, "the other window's")
        try #require(harness.controller.errorMessage != nil)
        harness.server.onRequest(nil)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A probe that fails once a pass has reached the server says nothing of
    /// it now.
    @Test func aProbeOvertakenByAPassLeavesTheLibraryReached() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let requests = Counter()
        harness.server.onRequest { _ in
            guard requests.next() == 1 else { return }
            #expect(await harness.controller.sync(library: harness.library))
            throw URLError(.timedOut)
        }
        await outage.pollRemote()
        #expect(harness.controller.reachedLibrary)
        harness.server.onRequest { _ in throw URLError(.timedOut) }
        await outage.pollRemote()
        #expect(!harness.controller.reachedLibrary)
    }

    /// A pass that got no answer about a deleted file leaves the deletion
    /// queued and names no failure. It is still owed.
    @Test func aDeletionTheServerGaveNoAnswerAboutIsTriedAgain() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        let other = try SyncHarness(server: harness.server)
        defer { other.tearDown() }
        let skill = "series-planner"
        let path = "Workspaces/Skills/\(skill)/SKILL.md"
        try await LampWorkspaceSkillStore.saveSkill(
            name: skill, description: "Plans a series", instructions: "Plan.", in: harness.root, defaults: harness.defaults
        )
        try #require(await harness.controller.sync(library: harness.library))
        try #require(await other.controller.sync(library: other.library))
        // Deleted on both. The other Mac's deletion is on the server first.
        try await LampWorkspaceSkillStore.deleteSkill(named: skill, in: other.root, defaults: other.defaults)
        try #require(await other.controller.sync(library: other.library))
        try await LampWorkspaceSkillStore.deleteSkill(named: skill, in: harness.root, defaults: harness.defaults)
        func queued() -> Bool { LampSyncRemovedModules.load(fromLibraryAt: harness.root).removedAt[path] != nil }
        harness.server.onRequest { request in
            if request.method == .revision, request.path == path { throw URLError(.networkConnectionLost) }
        }
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        try #require(harness.controller.errorMessage == nil)
        try #require(queued())
        harness.server.onRequest(nil)
        #expect(await outage.passes(polls: 3) == 0, "given time, as a file is")
        outage.wait(120)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(!queued())
        // Emptying the queue reads as local work once, as after any deletion.
        #expect(await outage.passes(polls: 3) == 1)
        outage.wait(86_400)
        #expect(await outage.passes { await outage.pollLocal() } == 0, "nothing is left")
    }

    /// Another Mac moves the library between this one's two looks at it. The
    /// pass goes on with the moved library, and no Move is offered.
    @Test func aLibraryMovedWhileItWasJudgedIsSyncedAsMoved() async throws {
        let (harness, outage) = try await outage(synced: false)
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        let other = try SyncHarness(server: harness.server)
        defer { other.tearDown() }
        _ = await other.controller.sync(library: other.library)
        try #require(other.controller.moveOffer == .migrate)
        try await outage.write("So loved")
        let looks = Counter()
        harness.server.onRequest { request in
            guard request.method == .revision, request.path == LampSyncFolderLayout.bundlePath,
                  looks.next() == 1 else { return }
            _ = await other.controller.move(library: other.library)
        }
        #expect(await harness.controller.sync(library: harness.library), "\(harness.controller.errorMessage ?? "")")
        try #require(other.controller.moveOffer == nil)
        #expect(harness.controller.moveOffer == nil)
        harness.server.onRequest(nil)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A sync asked for during a hand install waits for it, then runs.
    @Test func aSyncAskedForDuringAnInstallThatThenFailsIsTriedAgain() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let library = harness.library, controller = try #require(harness.controller)
        let file = harness.root.appendingPathComponent("study.lamp")
        try LampPersonalWritingFile.archive([LampDevotional(
            id: "entry", moduleID: "study", moduleName: "Study", title: "Day", content: "Notes"
        )], moduleID: "study", name: "Study").write(to: file)
        outage.server(.unreachable)
        try await outage.write("So loved")
        let (events, started) = AsyncStream<Void>.makeStream()
        let finish = DispatchSemaphore(value: 0)
        let install = Task {
            defer { started.finish() }
            return try await LampLibrary.$beforeModuleReplacements.withValue({
                started.finish()
                finish.wait()
            }) { try await controller.installAsking(from: file, library: library) }
        }
        for await _ in events {}
        // On the main actor, as this test is: once this test goes on, the
        // sync has reached its wait for the install.
        let said = outage.errors.count
        let (asking, asked) = AsyncStream<Void>.makeStream()
        let sync = Task { @MainActor in
            asked.finish()
            return await controller.sync(library: library)
        }
        for await _ in asking {}
        #expect(controller.isPassRunning && !controller.isSyncing)
        #expect(outage.errors.count == said, "it hasn't begun")
        finish.signal()
        _ = try await install.value
        #expect(await !sync.value)
        #expect(outage.errors.contains { $0 != nil }, "it ran, and failed")
        outage.server(.well)
        #expect(await outage.passes { await outage.pollRemote() } == 1)
        #expect(try await outage.noteElsewhere() == ["So loved"])
    }

    /// A folder has no server to probe: one that can't be read is asked for
    /// its bundle, and the same spacing holds.
    @Test(.enabled(if: geteuid() != 0, "root is not refused by permission bits"))
    func aFolderThatCouldNotBeReadIsTriedAgain() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let folder = try syncFolder(in: harness)
        func allow(_ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        defer { try? allow(0o755) }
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

    // MARK: Details being typed

    /// What each check asked of which address, as whom, since `before`.
    private func reached(_ harness: SyncHarness, since before: Int) -> Set<String> {
        Set(harness.server.connections.dropFirst(before).map { "\($0.username ?? "") \($0.url.absoluteString)" })
    }

    /// Part of an address can be a valid one. Neither the pass owed, new work
    /// nor another Mac's work takes a pass to it, nor to a new address as the old account.
    @Test func nothingGoesToAnAddressBeingTyped() async throws {
        let (harness, outage) = try await outage()
        defer { harness.tearDown() }
        let controller = harness.controller!, known = "\(SyncHarness.username) \(SyncHarness.endpoint)"
        @MainActor func writeFromAnotherMac() async throws {
            let other = try SyncHarness(server: harness.server)
            defer {
                other.tearDown()
                outage.hook()
            }
            _ = await other.controller.sync(library: other.library)
            _ = try await other.library.setPersonalVerseNote(reference: 43_003_017, content: "Elsewhere")
            #expect(await other.controller.sync(library: other.library))
        }
        outage.server(.unreachable)
        try await outage.write("So")
        #expect(await outage.passes() == 1)
        outage.server(.well)
        let before = harness.server.connections.count
        for address in ["https://elsewhere.invalid/d", "https://elsewhere.invalid/dav"] {
            controller.typedEndpoint = address
            #expect(await outage.passes(polls: 2) == (address.hasSuffix("d") ? 1 : 0), "the pass owed to the old one")
        }
        controller.typedUsername = "oth"
        try await outage.write("So loved")
        #expect(await outage.passes { await outage.pollLocal() } == 1)
        // Its first look since a pass is what the next is measured from.
        #expect(await outage.passes { await outage.pollRemote() } == 0)
        try await writeFromAnotherMac()
        #expect(await outage.passes { await outage.pollRemote() } == 1, "another Mac's work")
        // What it took in can have the local check start another.
        _ = await outage.passes(polls: 2)
        #expect(reached(harness, since: before) == [known])

        controller.typedUsername = "other"
        let typed = harness.server.connections.count
        controller.useTypedDetails()
        #expect(controller.typedEndpoint == nil && controller.typedUsername == nil)
        #expect(controller.updateWebDAVPassword(SyncHarness.password))
        // With nothing new to send, and nothing owed.
        #expect(await outage.passes(polls: 3) == 1)
        #expect(reached(harness, since: typed) == ["other https://elsewhere.invalid/dav"])
    }

    /// A password is for the account typed beside it, so saving it uses both.
    @Test func savingAPasswordUsesTheAccountTypedBesideIt() async throws {
        let (harness, _) = try await outage()
        defer { harness.tearDown() }
        harness.controller.typedEndpoint = "https://elsewhere.invalid/dav/"
        harness.controller.typedUsername = "other"
        #expect(harness.controller.updateWebDAVPassword("new"))
        #expect(harness.controller.endpoint == "https://elsewhere.invalid/dav/" && harness.controller.username == "other")
        // Forgotten with the rest, not used as the fields go.
        harness.controller.typedEndpoint = "https://later.invalid/"
        harness.controller.typedPassword = "later"
        harness.controller.forgetSyncDetails()
        harness.controller.finishTypedDetails()
        #expect(!harness.controller.hasRememberedDetails)
    }

    /// SwiftUI's text fields share one editor among every window, so a field
    /// given the caret in another suite's window would take it from this one.
    private final class OwnEditorWindow: NSWindow {
        private var editor: NSTextView?

        override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
            guard let shared = super.fieldEditor(createFlag, for: object) as? NSTextView,
                  !(object is NSSecureTextField) else { return super.fieldEditor(createFlag, for: object) }
            if editor == nil {
                // SwiftUI accepts only its own class.
                editor = (shared.classForCoder as? NSTextView.Type)?.init(frame: .zero)
                editor?.isFieldEditor = true
            }
            return editor
        }
    }

    /// The three fields as Settings has them, in a window off screen.
    @MainActor private final class DetailsForm {
        enum Field: Int, CaseIterable { case address, username, password }
        let controller: LibrarySyncController, quitting = NotificationCenter(), window: NSWindow
        private let host: NSHostingView<AnyView>

        init(_ controller: LibrarySyncController) async throws {
            self.controller = controller
            window = OwnEditorWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 300),
                                     styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(
                Form { [quitting] in WebDAVDetailFields(quitting: quitting) }.formStyle(.grouped).environmentObject(controller)
            ))
            window.contentView = host
            window.showOffScreen()
            await settle { self.fields.count == 3 }
            try #require(fields.map(\.stringValue) == [controller.endpoint, controller.username, ""])
            try #require(fields.last is NSSecureTextField)
        }

        func settle(until isDone: () -> Bool = { false }) async {
            for _ in 0..<200 where !isDone() {
                host.layoutSubtreeIfNeeded()
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
            }
        }

        private var fields: [NSTextField] { fields(in: host) }
        private func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { [$0 as? NSTextField].compactMap { $0 }.filter(\.isEditable) + fields(in: $0) }
        }

        @discardableResult
        func move(to field: Field, sourceLocation: SourceLocation = #_sourceLocation) async throws -> NSText {
            let field = fields[field.rawValue]
            try #require(window.makeFirstResponder(field))
            await settle()
            return try #require(field.currentEditor(), sourceLocation: sourceLocation)
        }

        @discardableResult
        func type(
            _ text: String, in field: Field, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws -> NSText {
            let editor = try await move(to: field, sourceLocation: sourceLocation)
            editor.selectAll(nil)
            (editor as? NSTextView)?.insertText(text, replacementRange: editor.selectedRange)
            await settle()
            return editor
        }

        enum Ending: CaseIterable {
            case returning, leaving, closing, quitting, anotherSection
            static let going: [Ending] = [.closing, .quitting, .anotherSection]
        }

        func end(_ ending: Ending) async {
            switch ending {
            case .returning: (window.firstResponder as? NSText)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            case .leaving: window.makeFirstResponder(nil)
            case .closing: window.close()
            case .quitting: quitting.post(name: NSApplication.willTerminateNotification, object: nil)
            case .anotherSection: host.rootView = AnyView(EmptyView())
            }
            // Lamp doesn't wait for a later turn as it quits.
            if ending != .quitting, ending != .closing { await settle() }
        }
    }

    /// Where a pass started now goes, as whom and with which password: "old" or "new".
    private func reached(_ harness: SyncHarness) async -> String {
        let before = harness.server.connections.count
        _ = await harness.controller.sync(library: harness.library)
        return Set(harness.server.connections.dropFirst(before).map { made in
            let place = made.url.absoluteString == SyncHarness.endpoint ? "old" : "new"
            let password = made.password.map { $0 == SyncHarness.password ? "old" : $0 } ?? "none"
            return "\(place) \(made.username ?? "nobody") \(password)"
        }).sorted().joined(separator: ", ")
    }

    @Test(arguments: DetailsForm.Ending.allCases)
    private func typedDetailsAreUsedOnceDoneWith(on ending: DetailsForm.Ending) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!, form = try await DetailsForm(controller)
        defer { form.window.close() }
        try await form.type("https://elsewhere.invalid/dav/", in: .address)
        try await form.type("other", in: .username)
        #expect(controller.typedEndpoint == "https://elsewhere.invalid/dav/" && controller.typedUsername == "other")
        #expect(controller.endpoint == SyncHarness.endpoint && controller.username == SyncHarness.username, "still being typed")
        // Another window closing says nothing of these fields.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: NSWindow())
        #expect(controller.endpoint == SyncHarness.endpoint)
        await form.end(ending)
        #expect(controller.endpoint == "https://elsewhere.invalid/dav/" && controller.username == "other")
        #expect(controller.typedEndpoint == nil && controller.typedUsername == nil)
        #expect(harness.passwords.writes.isEmpty)
    }

    @Test(arguments: DetailsForm.Field.allCases, DetailsForm.Field.allCases)
    private func movingAmongTheDetailsUsesNothing(from: DetailsForm.Field, to: DetailsForm.Field) async throws {
        guard from != to else { return }
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!, form = try await DetailsForm(controller)
        defer { form.window.close() }
        let typed = ["https://elsewhere.invalid/dav/", "other", "new"][from.rawValue]
        try await form.type(typed, in: from)
        try await form.move(to: to)
        #expect(controller.endpoint == SyncHarness.endpoint && controller.username == SyncHarness.username)
        #expect(harness.passwords.writes.isEmpty)
        switch from {
        case .address: #expect(controller.typedEndpoint == typed)
        case .username: #expect(controller.typedUsername == typed)
        case .password: #expect(controller.typedPassword == typed)
        }
    }

    /// The new account never meets the old password, nor the old account the new one.
    @Test(arguments: [true, false], ["Return", "Save"])
    func aPassAtAnyStepOfTheFormUsesOneAccount(hasOldPassword: Bool, saving: String) async throws {
        let harness = hasOldPassword ? try SyncHarness() : try SyncHarness(username: "", password: nil)
        defer { harness.tearDown() }
        let old = hasOldPassword ? "old \(SyncHarness.username) old" : "old nobody none"
        let controller = harness.controller!, form = try await DetailsForm(controller)
        defer { form.window.close() }
        #expect(await reached(harness) == old)
        try await form.type("https://elsewhere.invalid/dav/", in: .address)
        #expect(await reached(harness) == old, "the address typed")
        try await form.move(to: .username)
        #expect(await reached(harness) == old, "in the username")
        try await form.type("other", in: .username)
        #expect(await reached(harness) == old, "the username typed")
        try await form.move(to: .password)
        #expect(await reached(harness) == old, "in the password")
        try await form.type("new", in: .password)
        #expect(await reached(harness) == old, "the password typed")
        await form.end(.leaving)
        #expect(await reached(harness) == old, "left with the password unsaved")
        try await form.move(to: .username)
        await form.end(.returning)
        #expect(await reached(harness) == old, "Return beside an unsaved password")
        // As they are where the keychain refuses it.
        harness.passwords.refusesToStore = true
        #expect(!controller.saveTypedDetails() && controller.errorMessage != nil)
        #expect(controller.typedPassword == "new" && controller.typedUsername == "other")
        #expect(await reached(harness) == old, "not saved")
        harness.passwords.refusesToStore = false
        if saving == "Return" {
            try await form.move(to: .password)
            await form.end(.returning)
        } else {
            #expect(controller.saveTypedDetails())
        }
        #expect(controller.typedEndpoint == nil && controller.typedUsername == nil && controller.typedPassword.isEmpty)
        #expect(controller.passwordIsStored == true)
        #expect(await reached(harness) == "new other new")
    }

    /// Going saves a typed password with its account, or leaves sync where it was.
    @Test(arguments: DetailsForm.Ending.going, [true, false])
    private func aTypedPasswordIsSavedAsItsFieldGoes(_ ending: DetailsForm.Ending, canBeStored: Bool) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!, form = try await DetailsForm(controller)
        defer { form.window.close() }
        try await form.type("https://elsewhere.invalid/dav/", in: .address)
        try await form.type("other", in: .username)
        try await form.type("new", in: .password)
        harness.passwords.refusesToStore = !canBeStored
        await form.end(ending)
        #expect(controller.typedEndpoint == nil && controller.typedUsername == nil && controller.typedPassword.isEmpty)
        harness.passwords.refusesToStore = false
        #expect(await reached(harness) == (canBeStored ? "new other new" : "old \(SyncHarness.username) old"))
    }

    /// Where sources are only on this server, another account's password isn't kept for this one.
    @Test func aPasswordForAnotherAccountIsRefusedWhileLocked() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        controller.typedUsername = "other"
        controller.typedPassword = "new"
        harness.defaults.set(try JSONEncoder().encode(OffloadLock(
            source: SyncHarness.source, account: "user:" + SyncHarness.username)), forKey: "sync.offloadLock")
        try #require(controller.destinationIsLocked)
        #expect(!controller.saveTypedDetails() && controller.errorMessage != nil)
        #expect(harness.passwords.writes.isEmpty && controller.username == SyncHarness.username)
        controller.finishTypedDetails()
        // Alone, it is refused too, so Sync Now stops rather than syncing as the old account.
        controller.typedUsername = "other"
        #expect(!controller.saveTypedDetails() && controller.errorMessage != nil)
        #expect(controller.typedUsername == nil && controller.username == SyncHarness.username)
        controller.typedUsername = SyncHarness.username
        #expect(controller.saveTypedDetails())
        #expect(controller.typedUsername == nil && controller.typedPassword.isEmpty)
        // One for its own account is.
        controller.typedPassword = "new"
        #expect(controller.saveTypedDetails() && harness.passwords.password == "new")
    }
}
