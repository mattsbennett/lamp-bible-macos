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

    @Test func aChatThatWillNotStopRunsOutTheWait() async {
        var clock = Date(timeIntervalSince1970: 0)
        var cancels: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            within: 1,
            isBusy: { true },
            running: { ["stuck"] },
            cancel: { cancels.append($0) },
            now: { clock },
            pause: { clock.addTimeInterval(0.25) }
        )
        #expect(outcome == .stillBusy)
        #expect(cancels == ["stuck"])
    }

    /// The launch's pane gone, the polling ends: a reply begun afterwards,
    /// from another window or the phone, is not stopped for a Terminal that
    /// can no longer open.
    @Test func aGonePaneStopsNothingMore() async {
        var steps = 0
        var paneIsGone = false
        var cancels: [String] = []
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { true },
            running: { steps == 0 ? ["first reply"] : ["a reply begun from the phone"] },
            cancel: { cancels.append($0) },
            goOn: { !paneIsGone },
            pause: {
                steps += 1
                paneIsGone = true
            }
        )
        #expect(outcome == .abandoned)
        #expect(cancels == ["first reply"])
    }
}
