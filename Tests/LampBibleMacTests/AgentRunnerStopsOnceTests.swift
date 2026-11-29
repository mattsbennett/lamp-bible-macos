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
        let runner = AgentCLIProcessRunner()
        // The runner reads the server's lines in order, handing each on
        // before it acts on it: by the time it hands on `turn/started`, it
        // has taken the turn's id from the `turn/start` reply before it.
        // So the first Stop below finds a turn to interrupt, however busy
        // the machine, rather than the path for a turn not yet named.
        let turnKnown = Locked(false)
        let run = Task.detached {
            await runner.runCodexAppServer(
                executableName: fake.script.path, workingDirectory: fake.folder, writingServer: nil,
                threadID: nil, model: nil, effort: nil, prompt: "Go on", answerSeconds: 30,
                onLine: { line in
                    if line.contains(#""method":"turn/started""#) { turnKnown.mutate { $0 = true } }
                },
                onApprovals: { _ in }
            )
        }
        for _ in 0..<600 where !turnKnown.value {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(turnKnown.value)

        // Stop, then Stop again: the person, then a Terminal launch.
        runner.cancel()
        try await Task.sleep(for: .milliseconds(100))
        runner.cancel()
        try await Task.sleep(for: .milliseconds(800))
        // Inside the grace: interrupted once, and the process left alone.
        #expect(fake.sent.components(separatedBy: #""method":"turn/interrupt""#).count - 1 == 1)
        #expect(!fake.wasTermed)

        // The grace still ends in a stop: the path is whole.
        _ = await run.value
        #expect(fake.wasTermed)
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
        let runner = AgentCLIProcessRunner()
        // The Stop that lands before the start: nothing to signal yet.
        runner.stop(process)
        try process.run()
        defer {
            process.signalGroup(SIGKILL)
            _ = process.waitUntilExit(within: 2)
            process.release()
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The check after the start: the real ask to stop.
        runner.stop(process)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: termed.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: termed.path))
    }
}
