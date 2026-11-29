import Foundation
import Testing
@testable import LampBibleMacSupport

/// Launch, asked to stop a writing's chats first, stops that writing's alone
/// and waits, with a bound, until nothing is at work there.
@MainActor
struct AgentTerminalChatStopTests {
    private struct Chat: Equatable {
        let name: String
        let workspace: URL
        let isRunning: Bool
    }

    private func chosen(_ chats: [Chat], in workspace: URL) -> [String] {
        AgentTerminalChatStop.toStop(chats, in: workspace, workspace: \.workspace, isRunning: \.isRunning).map(\.name)
    }

    @Test func onlyThisWritingsRunningChatsAreStopped() {
        let writing = URL(fileURLWithPath: "/Lamp/Workspaces/writing-1", isDirectory: true)
        let chats = [
            Chat(name: "claude here", workspace: writing, isRunning: true),
            Chat(name: "codex here, idle", workspace: writing, isRunning: false),
            Chat(name: "same folder, spelled with a dot", workspace: URL(fileURLWithPath: "/Lamp/Workspaces/./writing-1"), isRunning: true),
            Chat(name: "another writing", workspace: URL(fileURLWithPath: "/Lamp/Workspaces/writing-2", isDirectory: true), isRunning: true),
            Chat(name: "a name it begins", workspace: URL(fileURLWithPath: "/Lamp/Workspaces/writing-10", isDirectory: true), isRunning: true),
            Chat(name: "a folder inside it", workspace: writing.appendingPathComponent("sources", isDirectory: true), isRunning: true),
            Chat(name: "a reader chat", workspace: URL(fileURLWithPath: "/Lamp/ReaderChats/tab-1", isDirectory: true), isRunning: true),
        ]
        #expect(chosen(chats, in: writing) == ["claude here", "same folder, spelled with a dot"])
    }

    @Test func nothingRunningStopsNothing() {
        let writing = URL(fileURLWithPath: "/Lamp/Workspaces/writing-1", isDirectory: true)
        #expect(chosen([Chat(name: "idle", workspace: writing, isRunning: false)], in: writing).isEmpty)
    }

    /// A reply that ended while the person was being asked leaves a quiet
    /// writing, with its waiting messages free to start once nothing holds
    /// them: confirming holds them all the same, and stops nothing.
    @Test func confirmingWithNothingRunningStillHoldsTheQueues() async {
        var cancels: [String] = []
        var holds = 0
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { false }, running: { ["reply"] }, cancel: { cancels.append($0) },
            hold: { holds += 1 }, pause: {}
        )
        #expect(outcome == .stopped)
        #expect(cancels.isEmpty)
        #expect(holds == 1)
    }

    /// Codex's and Antigravity's runners take a second cancel as the order
    /// to stop the process, cutting short the interrupt that lets the
    /// provider save its session: a run found running on later steps is
    /// not cancelled again.
    @Test func aRunStillRunningOnTheNextStepIsCancelledOnce() async {
        var steps = 0
        var cancels: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { steps < 4 },
            running: { ["codex reply"] },
            cancel: { cancels.append($0) },
            pause: { steps += 1 }
        )
        #expect(outcome == .stopped)
        #expect(steps == 4)
        #expect(cancels == ["codex reply"])
    }

    /// A turn still being prepared when the person answered runs only
    /// later: it is stopped then, as a run of its own, not missed by a stop
    /// made once.
    @Test func aTurnThatStartsWhileWaitingIsStoppedToo() async {
        var steps = 0
        var cancels: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { steps < 5 },
            running: {
                // The first reply takes two steps to end; the turn being
                // prepared starts running as it does.
                switch steps {
                case 0, 1: ["first turn"]
                case 2, 3: ["next turn"]
                default: []
                }
            },
            cancel: { cancels.append($0) },
            pause: { steps += 1 }
        )
        #expect(outcome == .stopped)
        #expect(cancels == ["first turn", "next turn"])
    }

    /// Held first, and again after every step, so each cancel comes after
    /// a hold and what was queued meanwhile waits too.
    @Test func theQueuesAreHeldBeforeEachStop() async {
        var steps = 0
        var events: [String] = []
        _ = await AgentTerminalChatStop.stop(
            isBusy: { steps < 2 },
            running: { ["turn \(steps)"] },
            cancel: { events.append("cancel \($0)") },
            hold: { events.append("hold") },
            pause: { steps += 1 }
        )
        #expect(events == ["hold", "cancel turn 0", "hold", "cancel turn 1", "hold"])
    }

    /// Ten seconds of time passing, on a monotonic clock the test moves.
    @Test func aChatThatWillNotStopRunsOutTheWait() async {
        var clock = ContinuousClock.now
        var cancels: [String] = []
        var pauses = 0
        let outcome = await AgentTerminalChatStop.stop(
            within: .seconds(1),
            isBusy: { true },
            running: { ["stuck"] },
            cancel: { cancels.append($0) },
            now: { clock },
            pause: {
                pauses += 1
                clock = clock.advanced(by: .milliseconds(250))
            }
        )
        #expect(outcome == .stillBusy)
        #expect(cancels == ["stuck"])
        #expect(pauses == 4)
    }

    /// The launch no longer wanted (its pane gone, or back in Chat), the
    /// polling ends at once: nothing more is held, and a reply begun
    /// afterwards, from another window or the phone, is not stopped.
    @Test func aLaunchNoLongerWantedHoldsAndStopsNothingMore() async {
        var steps = 0
        var wanted = true
        var events: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { true },
            running: { steps == 0 ? ["first reply"] : ["a reply begun from the phone"] },
            cancel: { events.append("cancel \($0)") },
            hold: { events.append("hold") },
            goOn: { wanted },
            pause: {
                steps += 1
                wanted = false
            }
        )
        #expect(outcome == .abandoned)
        #expect(events == ["hold", "cancel first reply"])
    }

    /// Walked away from before the stop began: nothing is held at all.
    @Test func aLaunchAbandonedBeforeItBeganHoldsNothing() async {
        var events: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { true },
            running: { ["reply"] },
            cancel: { events.append("cancel \($0)") },
            hold: { events.append("hold") },
            goOn: { false },
            pause: {}
        )
        #expect(outcome == .abandoned)
        #expect(events.isEmpty)
    }
}

/// A launch the person walked away from, by going back to Chat or closing
/// the pane, doesn't open its Terminal; a newer launch takes the place of
/// an older one.
@MainActor
struct AgentTerminalPendingLaunchesTests {
    @Test func aLaunchIsWantedUntilThePaneLeavesTerminalMode() {
        let launches = AgentTerminalPendingLaunches()
        let ticket = launches.begin()
        #expect(launches.isWanted(ticket))
        launches.abandonAll()
        #expect(!launches.isWanted(ticket))
    }

    @Test func aNewerLaunchTakesTheOlderOnesPlace() {
        let launches = AgentTerminalPendingLaunches()
        let older = launches.begin()
        let newer = launches.begin()
        #expect(!launches.isWanted(older))
        #expect(launches.isWanted(newer))
    }

    @Test func aLaunchAfterGoingBackToChatAndReturningIsWanted() {
        let launches = AgentTerminalPendingLaunches()
        let abandoned = launches.begin()
        launches.abandonAll()
        let again = launches.begin()
        #expect(!launches.isWanted(abandoned))
        #expect(launches.isWanted(again))
    }

    /// The pane went back to Chat (in this window or another, through the
    /// shared mode picker) while the person was being asked whether to stop
    /// a chat: their answer finds the launch voided and starts nothing, and
    /// the launch stays voided.
    @Test func aLaunchVoidedWhileThePersonIsAskedIsNotRevivedByTheirAnswer() {
        let launches = AgentTerminalPendingLaunches()
        let asked = launches.begin()
        launches.abandonAll()
        #expect(launches.resume(asked) == nil)
        #expect(!launches.isWanted(asked))
    }

    /// Still wanted, the answer carries the launch on under its own ticket.
    @Test func anAnswerCarriesTheLaunchOnUnderItsOwnTicket() {
        let launches = AgentTerminalPendingLaunches()
        let asked = launches.begin()
        #expect(launches.resume(asked) == asked)
        #expect(launches.isWanted(asked))
    }
}
