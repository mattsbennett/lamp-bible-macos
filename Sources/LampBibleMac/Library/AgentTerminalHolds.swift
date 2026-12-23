import Combine
import Darwin
import Foundation

/// The session running in each writing's Terminal. Claude's holds that
/// writing's chats until it ends, so nothing a chat's agent writes can
/// change the settings it runs under.
///
/// Claude Code reloads its settings while it runs, so a rule a chat's agent
/// wrote into the writing's `.claude/settings.local.json` would apply in an
/// open Terminal at once, past the check made as it opened (`decisions/0038`).
/// While one runs, no chat in that writing starts a turn, from any pane or the
/// phone.
///
/// Held from the hand-over and released only when the process Lamp started
/// is gone: by its exit, which the Terminal's watch reports even once its
/// view is taken down, or found gone when asked. Never by time, by what the
/// capture files say (an agent could write them), by the pane being hidden or
/// by the mode: a Terminal switched away from is still running. A hold 0038
/// took out failed by guessing when the CLI had read its settings; this one
/// asks only whether the process Lamp started is alive.
///
/// A writing runs one Terminal session at a time, of any provider: its
/// launch record, its capture folder and its draft are each one per writing,
/// so a second session would read the first's turns against its own record,
/// or leave them unread. A Terminal's process starts only against a launch
/// claimed here (`claim`), which another live launch in the writing refuses.
///
/// The boundary: the process Lamp started. A shell profile that hands the
/// session to tmux puts Claude in a server Lamp never sees.
@MainActor
final class AgentTerminalHolds: ObservableObject {
    static let shared = AgentTerminalHolds()

    enum State: Equatable {
        /// Handed its command, its process not started yet.
        case starting
        /// Running as this process, which began at this time: a pid can be
        /// reused once the process has gone.
        case running(pid: pid_t, began: Double)
    }

    struct Launch: Equatable {
        var workspace: String
        var state: State
        /// Whose session it is, so a launch refused for it can name it.
        var provider: AIProviderCLI
        /// A Claude Terminal's, which holds the writing's chats. Every
        /// provider's is kept, since an OpenCode turn starts beside none.
        var holdsChats: Bool { AgentTerminalHolds.holds(provider) }
    }

    /// What a claim came to.
    enum Claim<Prepared> {
        /// Held from now, and prepared.
        case granted(Prepared)
        /// Another launch is live in the writing; nothing was prepared.
        case refused(by: UUID, Launch)
    }

    @Published private(set) var launches: [UUID: Launch] = [:]
    /// Launches End was pressed for, still held until their process is
    /// gone: a login shell ignores the request to stop, and its command,
    /// typed a moment after it starts, mustn't be typed then.
    private(set) var endAsked: Set<UUID> = []

    /// Whether a Terminal of this provider holds its writing's chats: Claude
    /// Code's, which reloads its settings while it runs. Codex and OpenCode
    /// read theirs as they start, so the check made then covers them.
    nonisolated static func holds(_ provider: AIProviderCLI) -> Bool {
        provider == .claude
    }

    /// A writing's key, the same however its path is spelled.
    nonisolated static func key(_ workspace: URL) -> String {
        workspace.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Asked for by those awaiting a launch's end (`whenEnded`).
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    /// A Terminal is to be handed its command in this writing: held from
    /// now, before its process exists, unless another launch is live there.
    /// `preparing` runs only once the claim is granted, so a refused launch
    /// writes nothing, its launch record included; one that throws holds
    /// nothing.
    func claim<Prepared>(
        _ id: UUID, in workspace: URL, provider: AIProviderCLI, preparing: () throws -> Prepared
    ) rethrows -> Claim<Prepared> {
        if let live = live(in: workspace) { return .refused(by: live.id, live.launch) }
        launches[id] = Launch(workspace: Self.key(workspace), state: .starting, provider: provider)
        do {
            return .granted(try preparing())
        } catch {
            remove(id)
            throw error
        }
    }

    /// The launch live in this writing, if any: starting, or its process
    /// running. One found gone is let go at once, so this is for a launch's
    /// own steps, never a view's body.
    func live(in workspace: URL) -> (id: UUID, launch: Launch)? {
        let key = Self.key(workspace)
        for (id, launch) in launches where launch.workspace == key {
            if case .running(let pid, let began) = launch.state, !Self.isAlive(pid, began: began) {
                remove(id)
                continue
            }
            return (id, launch)
        }
        return nil
    }

    /// Returns once this launch is let go: its process gone, or dropped
    /// before it started. At once if it isn't held.
    func whenEnded(_ id: UUID) async {
        guard launches[id] != nil else { return }
        await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    /// Whether anything waits for this launch's end.
    func isAwaited(_ id: UUID) -> Bool { waiters[id] != nil }

    /// The one way a launch is let go, which tells those waiting on it.
    private func remove(_ id: UUID) {
        if launches[id] != nil { launches[id] = nil }
        for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume() }
    }

    /// Its process started. One that could not start ends the hold.
    func started(_ id: UUID, pid: pid_t) {
        guard var launch = launches[id] else { return }
        guard pid > 0 else {
            remove(id)
            return
        }
        // Its start time where the kernel says it; where it can't, 0, and the
        // process is held by its pid alone rather than let go unconfirmed.
        launch.state = .running(pid: pid, began: Self.beginning(of: pid) ?? 0)
        launches[id] = launch
    }

    /// Its process exited.
    func ended(_ id: UUID) {
        remove(id)
        if endAsked.remove(id) != nil { endedByEnd.insert(id) }
    }

    /// Launches whose process went because End was pressed, for the exit's
    /// handling to read once: such an exit is the person's, not a resume
    /// that failed, and nothing is to start again in its place.
    private var endedByEnd: Set<UUID> = []

    /// Whether this launch ended by End, asked once.
    func takeEndedByEnd(_ id: UUID) -> Bool { endedByEnd.remove(id) != nil }

    /// Whether End was pressed for this launch.
    func isEndAsked(_ id: UUID) -> Bool { endAsked.contains(id) }

    /// Whether this launch is still waiting for its process: false once it
    /// was dropped or ended before it started, when it mustn't start at all.
    func isPending(_ id: UUID) -> Bool {
        launches[id]?.state == .starting
    }

    /// A launch whose process never started: its view went, or was never
    /// made. One that started is ended by its exit alone.
    func dropIfNotStarted(_ id: UUID) {
        if launches[id]?.state == .starting { remove(id) }
    }

    /// Whether a Claude Terminal holds this writing's chats now. A process
    /// found gone is let go, after this returns, so asking from a view's body
    /// changes nothing while it is drawn.
    func isHeld(in workspace: URL) -> Bool {
        isLive(in: workspace) { $0.holdsChats }
    }

    /// Whether any provider's Terminal runs in this writing now.
    func hasTerminal(in workspace: URL) -> Bool {
        isLive(in: workspace) { _ in true }
    }

    private func isLive(in workspace: URL, _ counts: (Launch) -> Bool) -> Bool {
        let key = Self.key(workspace)
        var held = false
        var gone: [UUID] = []
        for (id, launch) in launches where launch.workspace == key && counts(launch) {
            switch launch.state {
            case .starting:
                held = true
            case .running(let pid, let began):
                if Self.isAlive(pid, began: began) { held = true } else { gone.append(id) }
            }
        }
        if !gone.isEmpty {
            DispatchQueue.main.async { [weak self] in
                for id in gone { self?.forgetIfGone(id) }
            }
        }
        return held
    }

    /// Ends the Terminal session in this writing, whichever provider's.
    func end(in workspace: URL, killAfter seconds: Double = 3) {
        let key = Self.key(workspace)
        for (id, launch) in launches where launch.workspace == key {
            end(id, killAfter: seconds)
        }
    }

    /// Ends this launch's session: asked to stop, then killed if it is still
    /// the same process a few seconds on. Its exit is reported as any exit
    /// is, which collects its last turns and lets the hold go. One not
    /// started yet is dropped.
    func end(_ id: UUID, killAfter seconds: Double = 3) {
        switch launches[id]?.state {
        case nil:
            return
        case .starting:
            remove(id)
        case .running(let pid, let began):
            endAsked.insert(id)
            if Self.isAlive(pid, began: began) { kill(pid, SIGTERM) }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                // Killed only as the same process, known by its start
                // time, and still this launch's: a pid can be reused.
                guard began != 0, self?.launches[id] != nil, Self.isAlive(pid, began: began) else { return }
                kill(pid, SIGKILL)
            }
        }
    }

    private func forgetIfGone(_ id: UUID) {
        guard case .running(let pid, let began) = launches[id]?.state, !Self.isAlive(pid, began: began) else { return }
        remove(id)
    }

    // MARK: - The process

    /// When a process began, from the kernel; nil if there is none.
    nonisolated static func beginning(of pid: pid_t) -> Double? {
        guard let info = processInfo(pid) else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// Whether the process that began at `began` is still running: not gone,
    /// not exited and waiting to be reaped, and not another process given
    /// the same pid since.
    ///
    /// A lookup that fails isn't taken for an exit: the process is alive if it
    /// can still be signalled. A start time not known (0) isn't compared.
    nonisolated static func isAlive(_ pid: pid_t, began: Double) -> Bool {
        guard let info = processInfo(pid) else { return kill(pid, 0) == 0 || errno == EPERM }
        guard info.kp_proc.p_stat != SZOMB else { return false }
        guard began != 0 else { return true }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000 == began
    }

    nonisolated private static func processInfo(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return info
    }
}
