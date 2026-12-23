import Darwin
import Foundation
import Testing
@testable import LampBibleMacSupport
import LampCore
@testable import LampBibleMac

/// A Claude Terminal holds its writing's chats from the hand-over until the
/// process Lamp started is gone, and nothing else lets it go. A writing runs
/// one Terminal session at a time, of any provider.
@MainActor
@Suite(.serialized)
struct AgentTerminalHoldsTests {
    private let holds = AgentTerminalHolds.shared
    private let providers: [AIProviderCLI] = [.claude, .codex, .openCode]

    /// A launch claimed with nothing to prepare: whether it was granted.
    @discardableResult
    private func begin(_ id: UUID, in place: URL, as provider: AIProviderCLI = .claude) -> Bool {
        if case .granted = holds.claim(id, in: place, provider: provider, preparing: {}) { return true }
        return false
    }

    private func workspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("holds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A process of the test's own, as the Terminal's would be.
    private func spawn(_ script: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try process.run()
        return process
    }

    private func waitUntil(_ seconds: Double = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func heldFromTheHandOverBeforeAnyProcess() throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let launch = UUID()
        begin(launch, in: place)
        defer { holds.dropIfNotStarted(launch) }
        #expect(holds.isHeld(in: place))
    }

    @Test func onlyClaudesTerminalHolds() {
        #expect(AgentTerminalHolds.holds(.claude))
        #expect(!AgentTerminalHolds.holds(.codex))
        #expect(!AgentTerminalHolds.holds(.openCode))
    }

    @Test func anotherWritingIsNotHeldAndALinkedPathIsTheSame() throws {
        let place = try workspace(), other = try workspace()
        defer { for url in [place, other] { try? FileManager.default.removeItem(at: url) } }
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("holds-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place)
        defer { try? FileManager.default.removeItem(at: link) }
        let launch = UUID()
        begin(launch, in: place)
        defer { holds.dropIfNotStarted(launch) }
        #expect(!holds.isHeld(in: other))
        #expect(holds.isHeld(in: link))
    }

    /// Nothing but the process's end lets it go: not the view's going while
    /// it runs, which is only ever a `dropIfNotStarted`.
    @Test func aRunningProcessHoldsUntilKilledFromOutside() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let process = try spawn("sleep 30")
        defer { if process.isRunning { process.terminate() } }
        let launch = UUID()
        begin(launch, in: place)
        holds.started(launch, pid: process.processIdentifier)
        holds.dropIfNotStarted(launch)
        #expect(holds.isHeld(in: place))
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        #expect(!holds.isHeld(in: place))
        // And is let go of once found gone.
        await waitUntil { holds.launches[launch] == nil }
        #expect(holds.launches[launch] == nil)
    }

    // MARK: One Terminal session at a time

    /// A second launch in a writing is refused while the first is live,
    /// whichever providers, however the path is spelled, and prepares
    /// nothing.
    @Test func aSecondLaunchInAWritingIsRefused() throws {
        for first in providers {
            for second in providers {
                let place = try workspace()
                defer { try? FileManager.default.removeItem(at: place) }
                let link = FileManager.default.temporaryDirectory.appendingPathComponent("holds-link-\(UUID().uuidString)")
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place)
                defer {
                    try? FileManager.default.removeItem(at: link)
                    try? FileManager.default.removeItem(at: place)
                }
                let running = UUID(), next = UUID()
                #expect(begin(running, in: place, as: first))
                defer { holds.dropIfNotStarted(running) }
                var prepared = 0
                for path in [place, link] {
                    guard case .refused(let by, let launch) = holds.claim(
                        next, in: path, provider: second, preparing: { prepared += 1 }
                    ) else {
                        Issue.record("\(second) was granted beside \(first)")
                        holds.dropIfNotStarted(next)
                        continue
                    }
                    #expect(by == running)
                    #expect(launch.provider == first)
                }
                #expect(prepared == 0)
                #expect(holds.launches[next] == nil)
            }
        }
    }

    /// A preparation that fails holds nothing, and the next launch is
    /// granted.
    @Test func aFailedPreparationHoldsNothing() throws {
        struct Failed: Error {}
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let failed = UUID()
        #expect(throws: Failed.self) {
            try holds.claim(failed, in: place, provider: .claude) { () throws -> Void in throw Failed() }
        }
        #expect(holds.launches[failed] == nil)
        #expect(!holds.hasTerminal(in: place))
        let next = UUID()
        #expect(begin(next, in: place))
        holds.dropIfNotStarted(next)
    }

    @Test func theNextLaunchIsGrantedOnceTheFirstEnds() throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let first = UUID(), second = UUID()
        #expect(begin(first, in: place, as: .codex))
        #expect(!begin(second, in: place))
        holds.ended(first)
        #expect(begin(second, in: place))
        holds.dropIfNotStarted(second)
    }

    /// Found gone when the next launch asks, a process lets its writing go
    /// though its exit was never reported.
    @Test func theNextLaunchIsGrantedOnceTheFirstsProcessIsFoundGone() throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let process = try spawn("sleep 30")
        defer { if process.isRunning { process.terminate() } }
        let first = UUID(), second = UUID()
        #expect(begin(first, in: place, as: .openCode))
        holds.started(first, pid: process.processIdentifier)
        #expect(!begin(second, in: place))
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        #expect(begin(second, in: place))
        #expect(holds.launches[first] == nil)
        holds.dropIfNotStarted(second)
    }

    // MARK: Waiting for a launch's end

    @MainActor private final class Order { var events: [String] = [] }

    /// What waits for a launch's end goes on once `letGo` lets it go, and
    /// not before. Asked whether the waiter went before awaiting it, so a
    /// waiter never resumed fails the test rather than hanging it.
    private func expectWaiterResumed(
        _ path: String,
        running: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation,
        letGo: (UUID, URL) async -> Void
    ) async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let process = running ? try spawn("sleep 30") : nil
        defer { if let process, process.isRunning { process.terminate() } }
        let launch = UUID()
        #expect(begin(launch, in: place), sourceLocation: sourceLocation)
        if let process { holds.started(launch, pid: process.processIdentifier) }
        let order = Order()
        let waiting = Task { @MainActor in
            await holds.whenEnded(launch)
            order.events.append("resumed")
        }
        // Registered before anything lets it go.
        while !holds.isAwaited(launch) { await Task.yield() }
        order.events.append("let go")
        await letGo(launch, place)
        #expect(holds.launches[launch] == nil, "\(path)", sourceLocation: sourceLocation)
        let resumed = !holds.isAwaited(launch)
        #expect(resumed, "\(path) left its waiter waiting", sourceLocation: sourceLocation)
        guard resumed else { return }
        await waiting.value
        #expect(order.events == ["let go", "resumed"], "\(path)", sourceLocation: sourceLocation)
    }

    @Test(.timeLimit(.minutes(1))) func whenEndedResumesOnTheExitReport() async throws {
        try await expectWaiterResumed("ended") { launch, _ in holds.ended(launch) }
        // One not held is waited for not at all.
        await holds.whenEnded(UUID())
    }

    @Test(.timeLimit(.minutes(1))) func whenEndedResumesWhenALaunchNotStartedIsEnded() async throws {
        try await expectWaiterResumed("end") { launch, _ in holds.end(launch) }
    }

    @Test(.timeLimit(.minutes(1))) func whenEndedResumesWhenALaunchNotStartedIsDropped() async throws {
        try await expectWaiterResumed("dropIfNotStarted") { launch, _ in holds.dropIfNotStarted(launch) }
    }

    @Test(.timeLimit(.minutes(1))) func whenEndedResumesWhenItsProcessCouldNotStart() async throws {
        try await expectWaiterResumed("started(pid: 0)") { launch, _ in holds.started(launch, pid: 0) }
    }

    /// Found gone by the next launch's look, before any exit report.
    @Test(.timeLimit(.minutes(1))) func whenEndedResumesWhenItsProcessIsFoundGoneByALaunch() async throws {
        try await expectWaiterResumed("live(in:)", running: true) { launch, place in
            guard case .running(let pid, _) = holds.launches[launch]?.state else { return }
            kill(pid, SIGKILL)
            while AgentTerminalHolds.isAlive(pid, began: 0) { await Task.yield() }
            _ = holds.live(in: place)
        }
    }

    /// Found gone by a view asking whether the writing is held, and let go
    /// after it asked.
    @Test(.timeLimit(.minutes(1))) func whenEndedResumesWhenItsProcessIsFoundGoneByAView() async throws {
        try await expectWaiterResumed("forgetIfGone", running: true) { launch, place in
            guard case .running(let pid, _) = holds.launches[launch]?.state else { return }
            kill(pid, SIGKILL)
            while AgentTerminalHolds.isAlive(pid, began: 0) { await Task.yield() }
            #expect(!holds.hasTerminal(in: place))
            while holds.launches[launch] != nil { await Task.yield() }
        }
    }

    /// End ends the writing's Terminal, whichever provider's.
    @Test func endEndsAnyProvidersTerminal() throws {
        for provider in providers {
            let place = try workspace()
            defer { try? FileManager.default.removeItem(at: place) }
            let launch = UUID()
            #expect(begin(launch, in: place, as: provider))
            holds.end(in: place)
            #expect(!holds.isPending(launch), "\(provider)")
            #expect(!holds.hasTerminal(in: place), "\(provider)")
        }
    }

    /// The first session's turns, ended before a second Launch, are taken in
    /// by the next read of the folder, against its own record: the refused
    /// launch neither drained them nor replaced the record.
    @Test func aRefusedLaunchLeavesTheFirstSessionsTurnsToBeTakenIn() throws {
        for second in providers {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("holds-store-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let place = folder.appendingPathComponent("workspace", isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            func prepare(_ provider: AIProviderCLI) throws -> String {
                try AgentTerminalLauncher.prepare(
                    providerID: provider.rawValue, executable: provider.rawValue, workspace: place, installID: "mac",
                    openCodeConfigDirectory: folder.appendingPathComponent("opencode", isDirectory: true),
                    launchRoot: folder.appendingPathComponent("launches", isDirectory: true)
                ).command
            }
            let first = UUID(), next = UUID()
            guard case .granted = try holds.claim(first, in: place, provider: .claude, preparing: { try prepare(.claude) })
            else {
                Issue.record("the first launch was refused")
                continue
            }
            defer { holds.dropIfNotStarted(first) }
            let session = try #require(AgentTerminalCaptureStore.loadLaunchRecord(in: place)?.sessionID)
            let began = Date()
            try hook("UserPromptSubmit", #","prompt":"Tighten the second paragraph""#, session: session, at: began, in: place)
            try hook("Stop", #","last_assistant_message":"Tightened.""#, session: session, at: began.addingTimeInterval(1), in: place)
            let recordURL = AgentTerminalCaptureStore.launchRecordURL(in: place)
            let record = try Data(contentsOf: recordURL)

            var prepared = 0
            let claim = try holds.claim(next, in: place, provider: second) { () throws -> String in
                prepared += 1
                return try prepare(second)
            }
            if case .granted = claim {
                Issue.record("\(second) was granted beside Claude")
                holds.dropIfNotStarted(next)
            }
            #expect(prepared == 0)
            #expect(try Data(contentsOf: recordURL) == record)

            let result = try AgentTerminalCaptureStore.ingest(workspace: place, installID: "mac")
            #expect(result.absorbedMessageCount == 2, "\(second)")
            #expect(result.endedTurnCount == 1, "\(second)")
            #expect(AgentChatTranscriptStore.load(providerID: "claude", in: place).messages.map(\.text)
                == ["Tighten the second paragraph", "Tightened."])
        }
    }

    /// A Claude Code hook's payload, dropped in the capture folder at `at`.
    private func hook(_ event: String, _ extra: String, session: String, at: Date, in workspace: URL) throws {
        let directory = AgentTerminalCaptureStore.captureDirectory(in: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("claude.\(UUID().uuidString.prefix(8)).json")
        try Data(#"{"session_id":"\#(session)","hook_event_name":"\#(event)"\#(extra)}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.creationDate: at, .modificationDate: at], ofItemAtPath: url.path)
    }

    /// Restart ends this pane's own session and waits for it to go before
    /// anything is prepared.
    @Test func restartPreparesNothingBeforeTheSessionIsGone() async {
        let own = UUID()
        var running: UUID? = own
        var events: [String] = []
        // As the pane does: an ended session means starting again.
        for _ in 0..<3 {
            let step = await AgentTerminalOneSession.step(
                running: running, own: own, agreed: nil,
                end: { events.append($0 == own ? "end" : "end another") },
                whenGone: { _ in
                    events.append("gone")
                    running = nil
                }
            )
            if step == .open {
                events.append("prepare")
                break
            }
        }
        #expect(events == ["end", "gone", "prepare"])
    }

    /// Another's session is asked about, and ended only once the person
    /// agreed.
    @Test func anotherSessionIsEndedOnlyOnceAgreed() async {
        let other = UUID(), own = UUID()
        var ended: [UUID] = []
        let asked = await AgentTerminalOneSession.step(
            running: other, own: own, agreed: nil, end: { ended.append($0) }, whenGone: { _ in }
        )
        #expect(asked == .ask(other))
        #expect(ended.isEmpty)
        let agreed = await AgentTerminalOneSession.step(
            running: other, own: own, agreed: other, end: { ended.append($0) }, whenGone: { _ in }
        )
        #expect(agreed == .ended(other))
        #expect(ended == [other])
        let open = await AgentTerminalOneSession.step(
            running: nil, own: own, agreed: nil, end: { ended.append($0) }, whenGone: { _ in }
        )
        #expect(open == .open)
    }

    /// A writing's Terminal is prepared in one place, only once its launch
    /// is claimed, and its view is told the claim. Read from the source: the
    /// order is in a view's launch, with no seam to test it through.
    @Test func aWritingsTerminalIsPreparedOnlyUnderAClaim() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("Sources").path)
            .filter { $0.hasSuffix(".swift") }
            .map { try String(contentsOf: root.appendingPathComponent("Sources").appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        func count(_ pattern: String, in text: String) throws -> Int {
            try NSRegularExpression(pattern: pattern).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
        #expect(try count(#"AgentTerminalLauncher\.prepare\("#, in: sources) == 1)
        #expect(try count(#"\.claim\(\w+, in: [^,]+, provider:"#, in: sources) == 1)

        let pane = try String(
            contentsOf: root.appendingPathComponent("Sources/LampBibleMac/Library/DevotionalAgentWorkspaceView.swift"),
            encoding: .utf8
        )
        // The one preparation, called once, inside the claim's closure.
        let prepareFunction = try #require(pane.range(of: "private func prepareTerminalLaunch("))
        #expect(pane[prepareFunction.upperBound...].prefix(while: { $0 != "}" }).contains("AgentTerminalLauncher.prepare("))
        #expect(try count(#"prepareTerminalLaunch\("#, in: pane) == 2)
        #expect(pane.range(of: #"\.claim\(\w+, in: [^,]+, provider: \w+\) \{\s*try prepareTerminalLaunch\("#, options: .regularExpression) != nil)
        // The writing's Terminal is the one given its launch.
        let terminalPane = try #require(pane.range(of: "private var terminalPane: some View {"))
        let view = try #require(pane.range(of: "EmbeddedAITerminalView(", range: terminalPane.upperBound..<pane.endIndex))
        let end = try #require(pane.range(of: ".inset()", range: view.upperBound..<pane.endIndex))
        #expect(pane[view.upperBound..<end.lowerBound].contains("holdID: terminalID"))

        // In the launch: the session running is ended first, then its last
        // turns are collected, then the launch is claimed.
        let start = try #require(pane.range(of: "    private func launch("))
        let stop = try #require(pane.range(of: "\n    private func ", range: start.upperBound..<pane.endIndex))
        let launch = pane[start.upperBound..<stop.lowerBound]
        let step = try #require(launch.range(of: "AgentTerminalOneSession.step("))
        let collect = try #require(launch.range(of: "collectTerminalTurns(in: workspaceURL)"))
        let claimed = try #require(launch.range(of: "holds.claim("))
        #expect(step.lowerBound < collect.lowerBound, "the last turns collected before the session running is ended")
        #expect(collect.lowerBound < claimed.lowerBound, "the launch claimed before the last turns are collected")
    }

    @Test func aProcessThatCouldNotStartHoldsNothing() throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let launch = UUID()
        begin(launch, in: place)
        holds.started(launch, pid: 0)
        #expect(!holds.isHeld(in: place))
    }

    /// End asks it to stop, and a process that ignores that is held until
    /// it is killed.
    @Test func endStopsEvenAProcessThatIgnoresTerm() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let process = try spawn("trap '' TERM; exec sleep 30")
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // Its trap set before it is asked to stop.
        try await Task.sleep(for: .milliseconds(200))
        let launch = UUID()
        begin(launch, in: place)
        holds.started(launch, pid: process.processIdentifier)
        holds.end(in: place, killAfter: 0.5)
        try await Task.sleep(for: .milliseconds(200))
        #expect(holds.isHeld(in: place), "held while it ignores the request to stop")
        await waitUntil { !process.isRunning }
        #expect(!process.isRunning)
        #expect(!holds.isHeld(in: place))
    }

    /// Ended before its process started, it isn't pending, so the Terminal
    /// doesn't start it at all.
    /// End is remembered until the process goes, so the Terminal doesn't type
    /// Claude's command into a shell that ignored the request to stop.
    @Test func endIsRememberedUntilTheProcessGoes() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let process = try spawn("trap '' TERM; exec sleep 30")
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // Its trap set before it is asked to stop.
        try await Task.sleep(for: .milliseconds(200))
        let launch = UUID()
        begin(launch, in: place)
        holds.started(launch, pid: process.processIdentifier)
        #expect(!holds.isEndAsked(launch))
        holds.end(in: place, killAfter: 30)
        #expect(holds.isEndAsked(launch))
        #expect(holds.isHeld(in: place))
        holds.ended(launch)
        #expect(!holds.isEndAsked(launch))
        // Its exit read once as the person's, never as a failed resume.
        #expect(holds.takeEndedByEnd(launch))
        #expect(!holds.takeEndedByEnd(launch))
    }

    @Test func endClearsALaunchNotStartedYet() throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let launch = UUID()
        begin(launch, in: place)
        #expect(holds.isPending(launch))
        holds.end(in: place)
        #expect(!holds.isHeld(in: place))
        #expect(!holds.isPending(launch))
    }

    /// The pid of a process gone and given to another doesn't hold.
    @Test func aReusedPidIsNotTheSameProcess() throws {
        let process = try spawn("sleep 30")
        defer { process.terminate() }
        let began = try #require(AgentTerminalHolds.beginning(of: process.processIdentifier))
        #expect(AgentTerminalHolds.isAlive(process.processIdentifier, began: began))
        #expect(!AgentTerminalHolds.isAlive(process.processIdentifier, began: began - 1))
    }

    /// The chat's model is the last line: nothing starts in a held writing,
    /// whoever asked.
    @Test func aHeldWritingsChatSendsNothing() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let launch = UUID()
        begin(launch, in: place)
        defer { holds.dropIfNotStarted(launch) }
        let model = KeptAgentChats.model(provider: .codex, workspace: place, mode: .writing)
        defer { KeptAgentChats.drop(model) }
        let taken = await model.send("Hello", contextualPrompt: "Hello", inConversation: model.conversationID)
        #expect(!taken)
        #expect(!model.isRunning)
        #expect(model.messages.isEmpty)
    }

    /// A Launch stopping the writing's chats holds a waiting message already
    /// taken to send along with the rest: it goes back to waiting, held,
    /// rather than out to the provider.
    @Test func aWaitingMessageTakenToSendIsHeldWithTheRest() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let model = KeptAgentChats.model(provider: .codex, workspace: place, mode: .writing)
        defer {
            model.releaseQueue()
            KeptAgentChats.drop(model)
        }
        model.load()
        let first = try #require(model.enqueue("first"))
        try #require(model.enqueue("second") != nil)
        #expect(model.reserveNextQueued()?.id == first)
        KeptAgentChats.holdQueues(in: place)
        #expect(model.queueHeld)
        let taken = await model.send(
            "first", contextualPrompt: "first", messageID: first, inConversation: model.conversationID
        )
        #expect(!taken)
        #expect(!model.isRunning)
        #expect(model.queued.map(\.id).contains(first))
    }

    /// A held queue is read at the send by the message's being in it, not by
    /// which message is reserved: a phone's turn completing in the same chat
    /// clears another message's reservation, and that message still waits.
    @Test func aClearedReservationStillCannotSendWhileHeld() async throws {
        let place = try workspace()
        defer { try? FileManager.default.removeItem(at: place) }
        let model = KeptAgentChats.model(provider: .codex, workspace: place, mode: .writing)
        defer {
            model.releaseQueue()
            KeptAgentChats.drop(model)
        }
        model.load()
        let first = try #require(model.enqueue("first"))
        #expect(model.reserveNextQueued()?.id == first)
        // A phone's turn: its id was never a queued message's.
        model.completeQueued(UUID())
        #expect(!model.isReserved(first))
        KeptAgentChats.holdQueues(in: place)
        #expect(model.queueHeld)
        let taken = await model.send(
            "first", contextualPrompt: "first", messageID: first, inConversation: model.conversationID
        )
        #expect(!taken)
        #expect(!model.isRunning)
        #expect(model.queued.map(\.id).contains(first))
    }
}
