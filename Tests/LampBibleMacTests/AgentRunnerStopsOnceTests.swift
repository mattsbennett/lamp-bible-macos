import Foundation
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// A run is asked to stop once, whoever asks again: Stop pressed twice, or a
/// Terminal launch stopping a reply someone already stopped. For Codex the
/// first ask is the protocol's interrupt, with a grace to end the turn and
/// save the session before the process is stopped; a second ask must not cut
/// that short.
struct AgentRunnerStopsOnceTests {
    /// The graces a runner's stops have started, held until the test says
    /// that one has run out: on a busy machine a provider can take longer
    /// than a grace to do what the test waits for.
    private final class HeldGraces: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: [Double] = []
        /// What each grace does when it runs out, taken as it does: a step
        /// holds its runner, which holds these graces.
        private var steps: [(@Sendable () -> Void)?] = []
        private var isOver = false

        /// Each grace started, in seconds, in order.
        var started: [Double] { lock.withLock { seconds } }

        func runner() -> AgentCLIProcessRunner {
            AgentCLIProcessRunner(afterGrace: { [self] grace, step in
                let runsNow = lock.withLock {
                    seconds.append(grace)
                    steps.append(isOver ? nil : step)
                    return isOver
                }
                if runsNow { step() }
            })
        }

        /// Fails the test if that grace never started, or has run out.
        func runOut(_ index: Int, at line: SourceLocation = #_sourceLocation) throws {
            let left = lock.withLock { () -> (@Sendable () -> Void)? in
                guard steps.indices.contains(index) else { return nil }
                defer { steps[index] = nil }
                return steps[index]
            }
            let step = try #require(left, "No grace \(index) is running", sourceLocation: line)
            step()
        }

        /// Lets every grace still running run out, and any started later at
        /// once, so a test that fails halfway still ends its process.
        func end() {
            let left = lock.withLock {
                isOver = true
                defer { steps = steps.map { _ in nil } }
                return steps.compactMap { $0 }
            }
            left.forEach { $0() }
        }
    }

    private static let cancelGrace = AgentCLIProcessRunner.acpCancelGraceSeconds
    private static let stopGrace = AgentCLIProcessRunner.stopGraceSeconds

    /// Waits for what a process or a run does. Counted in looks rather than
    /// seconds, so a slow machine gets longer; what never comes fails here,
    /// by the line that waited for it.
    private func wait(until isDone: () -> Bool, at line: SourceLocation = #_sourceLocation) async throws {
        var left = 6_000
        while left > 0, !isDone() {
            left -= 1
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(isDone(), "It never came", sourceLocation: line)
    }

    private func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    private struct Fake: Sendable {
        let folder: URL
        var script: URL { folder.appendingPathComponent("codex") }
        var log: URL { folder.appendingPathComponent("sent.log") }
        /// Touched when the server is sent SIGTERM, which it ignores.
        var termed: URL { folder.appendingPathComponent("termed") }
        var sent: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        var wasTermed: Bool { FileManager.default.fileExists(atPath: termed.path) }
    }

    /// An app server that starts a turn and never ends it, interrupted or not.
    private func fake() throws -> Fake {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-stop-once-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fake = Fake(folder: folder)
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let lines = [
            "#!/bin/sh",
            "log=\(quoted(fake.log.path)); termed=\(quoted(fake.termed.path))",
            #"trap 'touch "$termed"' TERM"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"while :; do if read -r l; then printf '%s\n' "$l" >> "$log"; else sleep 0.05; fi; done"#,
        ]
        try lines.joined(separator: "\n").write(to: fake.script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.script.path)
        return fake
    }

    @Test func aRunAlreadyStoppingIsNotStoppedAgain() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        let graces = HeldGraces()
        let runner = graces.runner()
        let asks = Locked(0)
        runner.stopAskedForTesting = { asks.mutate { $0 += 1 } }
        // The runner reads the server's lines in order, handing each on
        // before it acts on it: by the time it hands on `turn/started`, it
        // has taken the turn's id from the `turn/start` reply before it.
        // So the first Stop below finds a turn to interrupt, however busy
        // the machine, rather than the path for a turn not yet named.
        let turnKnown = Locked(false), ended = Locked(false)
        Task.detached {
            _ = await runner.runCodexAppServer(
                helperTurn: UUID(),
                executableName: fake.script.path, workingDirectory: fake.folder, writingServer: nil,
                threadID: nil, model: nil, effort: nil, prompt: "Go on", answerSeconds: 30,
                onLine: { line in
                    if line.contains(#""method":"turn/started""#) { turnKnown.mutate { $0 = true } }
                },
                onApprovals: { _ in }
            )
            ended.mutate { $0 = true }
        }
        defer {
            runner.cancel()
            graces.end()
        }
        try await wait { turnKnown.value }

        // Stop, then Stop again: the person, then a Terminal launch.
        runner.cancel()
        try await wait { asks.value == 1 }
        runner.cancel()
        try await wait { asks.value == 2 }
        // Interrupted, and left alone for its grace: a stop would have
        // started a grace of its own, to the SIGKILL.
        #expect(graces.started == [Self.cancelGrace])
        try await wait { fake.sent.contains(#""method":"turn/interrupt""#) }
        #expect(!fake.wasTermed)

        // The grace still ends in a stop: the path is whole.
        try graces.runOut(0)
        #expect(graces.started == [Self.cancelGrace, Self.stopGrace])
        try await wait { fake.wasTermed }
        try graces.runOut(1)
        try await wait { ended.value }
        // Interrupted once.
        #expect(fake.sent.components(separatedBy: #""method":"turn/interrupt""#).count - 1 == 1)
    }

    /// A Stop between a run's last check and its process starting has
    /// nothing to signal, and isn't counted: the check after the start
    /// sends the real one, so the provider is asked, and can save, rather
    /// than run on until it is killed.
    @Test func aStopBeforeTheProcessStartsDoesNotCountAsTheStop() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("stop-before-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let termed = folder.appendingPathComponent("termed")
        let ready = folder.appendingPathComponent("ready")
        let process = AgentSpawnedProcess()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", #"trap 'touch "$1"' TERM; touch "$2"; while :; do sleep 0.05; done"#,
            "sh", termed.path, ready.path,
        ]
        let graces = HeldGraces()
        let runner = graces.runner()
        // The Stop that lands before the start: nothing to signal yet.
        runner.stop(process)
        try process.run()
        defer {
            graces.end()
            process.signalGroup(SIGKILL)
            _ = process.waitUntilExit(within: 2)
            process.release()
        }
        try await wait { FileManager.default.fileExists(atPath: ready.path) }
        // The check after the start: the real ask to stop.
        runner.stop(process)
        try await wait { FileManager.default.fileExists(atPath: termed.path) }
    }

    /// An OpenCode run is interrupted first, as Ctrl-C would, so OpenCode
    /// ends the turn and marks the session interrupted; ended by SIGTERM
    /// instead, its shared service takes the session up again at its next
    /// start. Then, still running, it is stopped as any CLI is. No other
    /// CLI is sent SIGINT.
    @Test(arguments: [true, false])
    func onlyAnOpenCodeRunIsInterruptedBeforeItIsStopped(openCode: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-first-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("signals.log")
        let script = folder.appendingPathComponent(openCode ? "opencode" : "claude")
        // Writes down each signal, in order; SIGINT is only noted, so the
        // stop that follows it is seen too.
        try [
            "#!/bin/sh",
            "log='\(log.path)'",
            #"trap 'echo INT >> "$log"' INT"#,
            #"trap 'echo TERM >> "$log"; exit 0' TERM"#,
            "echo started",
            "while :; do sleep 0.05; done",
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let graces = HeldGraces()
        let runner = graces.runner()
        let started = Locked(false), ended = Locked(false)
        Task.detached {
            _ = await runner.run(
                executableName: script.path,
                arguments: openCode ? ["run", "--format", "json", "--", "Go on"] : ["-p", "--", "Go on"],
                workingDirectory: folder,
                onLine: { line in if line.contains("started") { started.mutate { $0 = true } } }
            )
            ended.mutate { $0 = true }
        }
        defer {
            runner.cancel()
            graces.end()
        }
        try await wait { started.value }
        runner.cancel()
        if openCode {
            #expect(graces.started == [Self.cancelGrace])
            try await wait { text(log) == "INT\n" }
            try graces.runOut(0)
        }
        try await wait { ended.value }
        let sent = text(log).split(separator: "\n").map(String.init)
        #expect(sent == (openCode ? ["INT", "TERM"] : ["TERM"]))
    }

    /// An OpenCode run that ends on its interrupt is not sent the stop.
    @Test func aRunThatEndsOnItsInterruptIsNotStopped() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-confirmed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("signals.log")
        let script = folder.appendingPathComponent("opencode")
        try [
            "#!/bin/sh",
            "log='\(log.path)'",
            #"trap 'echo INT >> "$log"; exit 130' INT"#,
            #"trap 'echo TERM >> "$log"; exit 0' TERM"#,
            "echo started",
            "while :; do sleep 0.05; done",
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let graces = HeldGraces()
        let runner = graces.runner()
        let started = Locked(false), ended = Locked(false)
        Task.detached {
            _ = await runner.run(
                executableName: script.path, arguments: ["run", "--format", "json"], workingDirectory: folder,
                onLine: { line in if line.contains("started") { started.mutate { $0 = true } } }
            )
            ended.mutate { $0 = true }
        }
        defer {
            runner.cancel()
            graces.end()
        }
        try await wait { started.value }
        runner.cancel()
        try await wait { ended.value }
        #expect(text(log) == "INT\n")
        #expect(graces.started == [Self.cancelGrace])
    }

    @Test func theInterruptIsOpenCodesRunAlone() {
        func first(_ path: String, _ arguments: [String]) -> Bool {
            AgentCLIStopOrder.interruptsFirst(executable: URL(fileURLWithPath: path), arguments: arguments)
        }
        #expect(first("/Users/someone/.opencode/bin/opencode", ["run", "--format", "json"]))
        #expect(first("/opt/homebrew/bin/opencode", ["run", "--", "Go on"]))
        #expect(!first("/opt/homebrew/bin/opencode", ["acp"]))
        #expect(!first("/opt/homebrew/bin/opencode", ["serve", "--service"]))
        #expect(!first("/usr/local/bin/claude", ["run"]))
        #expect(!first("/usr/local/bin/codex", ["exec", "--json"]))
        #expect(!first("/usr/local/bin/opencode-helper", ["run"]))
    }

    /// What a run is given on its input reaches it whole, then its end: a
    /// prompt longer than a pipe holds, starting with `-`, with quotes and
    /// lines in it.
    @Test func aRunReadsItsInputWhole() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("run-input-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let read = folder.appendingPathComponent("read.txt")
        let script = folder.appendingPathComponent("opencode")
        try ["#!/bin/sh", "cat > '\(read.path)'", "echo done"].joined(separator: "\n")
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let prompt = "- a list, \"quoted\"\nand more\n" + String(repeating: "Lamp ", count: 40_000)
        let result = await AgentCLIProcessRunner().run(
            executableName: script.path, arguments: ["run"], workingDirectory: folder, standardInput: prompt
        )
        #expect(result.exitCode == 0)
        #expect((try? String(contentsOf: read, encoding: .utf8)) == prompt)
    }

    /// How a run is stopped is set as it is made the running one, before it
    /// starts. A Stop before the start has nothing to signal; the one after,
    /// as the run's own check after its start sends, interrupts it first.
    @Test func anOpenCodeRunIsInterruptedFromItsStart() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-from-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("signals.log")
        let ready = folder.appendingPathComponent("ready")
        let process = AgentSpawnedProcess()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", #"trap 'echo INT >> "$1"' INT; trap 'echo TERM >> "$1"; exit 0' TERM; touch "$2"; while :; do sleep 0.05; done"#,
            "sh", log.path, ready.path,
        ]
        let graces = HeldGraces()
        let runner = graces.runner()
        runner.adopt(process, interruptsFirst: true)
        // The Stop that lands before the start: nothing to signal yet.
        runner.stop(process)
        try process.run()
        defer {
            graces.end()
            process.signalGroup(SIGKILL)
            _ = process.waitUntilExit(within: 2)
            process.release()
        }
        // Nothing comes of the first Stop: no signal, and no grace that
        // would end in one.
        #expect(graces.started.isEmpty)
        try await wait { FileManager.default.fileExists(atPath: ready.path) }
        runner.stop(process)
        try await wait { !text(log).isEmpty }
        // The interrupt, and not yet the stop, which waits out its grace.
        #expect(text(log) == "INT\n")
        #expect(graces.started == [Self.cancelGrace])
    }

    /// A version read from one OpenCode is not taken for another's when the
    /// other's can't be read: each is kept by the program's identity, not
    /// its name, so a second installation gets version 1's reader settings.
    @Test func aVersionIsKeptForTheProgramItWasReadFrom() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode-identity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var programs: [URL] = []
        for folder in ["one", "two"] {
            let directory = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let program = directory.appendingPathComponent("opencode")
            try "#!/bin/sh\necho opencode v2.0.32\n".write(to: program, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            programs.append(program)
        }
        let runner = AgentCLIProcessRunner()
        let first = try #require(runner.identity(ofExecutableNamed: programs[0].path))
        let second = try #require(runner.identity(ofExecutableNamed: programs[1].path))
        #expect(first != second)
        #expect(runner.identity(ofExecutableNamed: programs[0].path) == first)
        AgentChatCLIVersion.noteOpenCodeMajor(2, executable: first)
        #expect(AgentChatCLIVersion.openCodeReaderSettingsMajor(probed: nil, executable: first) == 2)
        // The second's probe failed: version 1's settings, not the first's.
        #expect(AgentChatCLIVersion.openCodeReaderSettingsMajor(probed: nil, executable: second) == 1)
        #expect(AgentChatCLIVersion.openCodeReaderSettingsMajor(probed: nil, executable: nil) == 1)
    }

    /// A run that couldn't be found or spawned never started, so no Stop
    /// after it says a step may still be finishing or holds what waits.
    @Test func aRunThatCouldNotStartIsNotStarted() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("opencode").path
        let result = await AgentCLIProcessRunner().run(
            executableName: missing, arguments: ["run"], workingDirectory: FileManager.default.temporaryDirectory
        )
        #expect(result.launchError != nil)
        #expect(!result.started)
        #expect(AgentCLIProcessResult.stoppedBeforeStarting.started == false)
    }

    /// A version is held to the program that gave it: one replaced since
    /// its probe is a program whose version wasn't read.
    @Test func aVersionHoldsOnlyForTheProgramThatGaveIt() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode-replaced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("opencode")
        func install(_ version: String) throws {
            let draft = folder.appendingPathComponent("draft")
            try "#!/bin/sh\necho opencode v\(version)\n".write(to: draft, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: draft.path)
            _ = try FileManager.default.replaceItemAt(program, withItemAt: draft)
        }
        try install("2.0.32")
        let runner = AgentCLIProcessRunner()
        let reading = runner.versionReading(ofExecutableNamed: program.path)
        #expect(reading.major == 2)
        #expect(reading.identity == runner.identity(ofExecutableNamed: program.path))
        #expect(AgentChatCLIVersion.versionStillHolds(
            readFrom: reading.identity, now: runner.identity(ofExecutableNamed: program.path)
        ))
        // Replaced, by another release, before the turn launches.
        try install("1.0.5-replaced")
        let now = runner.identity(ofExecutableNamed: program.path)
        #expect(now != nil && now != reading.identity)
        #expect(!AgentChatCLIVersion.versionStillHolds(readFrom: reading.identity, now: now))
        #expect(!AgentChatCLIVersion.versionStillHolds(readFrom: nil, now: now))
        #expect(!AgentChatCLIVersion.versionStillHolds(readFrom: reading.identity, now: nil))
        // So the turn reads no version, and gets the settings of none read.
        #expect(AgentChatCLIVersion.openCodeReaderSettingsMajor(probed: nil, executable: now) == 1)
    }
}
