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

    @Test func aQuietWritingIsNotStoppedAtAll() async {
        var stops = 0
        let outcome = await AgentTerminalChatStop.stop(isBusy: { false }, stop: { stops += 1 }, pause: {})
        #expect(outcome == .stopped)
        #expect(stops == 0)
    }

    /// A turn still being prepared when the person answered runs only
    /// later: it is stopped then, not missed by a stop made once.
    @Test func aTurnThatStartsWhileWaitingIsStoppedToo() async {
        var running = true
        var preparing = true
        var stops = 0
        let outcome = await AgentTerminalChatStop.stop(
            isBusy: { running || preparing },
            stop: {
                stops += 1
                // The first stop ends the reply that was running; the turn
                // being prepared starts running after it, and the next stop
                // ends that.
                if stops == 1 {
                    running = false
                } else if stops == 2 {
                    preparing = false
                    running = true
                } else {
                    running = false
                }
            },
            pause: {}
        )
        #expect(outcome == .stopped)
        #expect(stops == 3)
    }

    @Test func aChatThatWillNotStopRunsOutTheWait() async {
        var clock = Date(timeIntervalSince1970: 0)
        var stops = 0
        let outcome = await AgentTerminalChatStop.stop(
            within: 1,
            isBusy: { true },
            stop: { stops += 1 },
            now: { clock },
            pause: { clock.addTimeInterval(0.25) }
        )
        #expect(outcome == .stillBusy)
        #expect(stops == 4)
    }
}
