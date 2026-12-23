import Foundation
import Testing

/// `scripts/check-mcp-clients.py --record`, the recorder each client the check
/// runs starts in place of lamp-mcp, run as a client runs it, against a
/// stand-in helper.
///
/// A recorder that outlives its helper leaves the client waiting on a server
/// that is gone, so each wait here is bounded: past the bound the recorder is
/// killed and the test fails, rather than blocking on a read.
struct ClientCheckRecorderTests {
    static let request = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    static let reply = #"{"jsonrpc":"2.0","id":1,"result":{}}"#

    /// Codex's reproduction: the helper replies, then exits 64 while the
    /// client still holds its input open. The recorder records the end at
    /// once, passes the reply on, closes its output and exits 64.
    @Test func ahelperThatExitsWhileItsInputIsOpenEndsTheRecorder() throws {
        let run = try RecorderRun(helper: """
            #!/bin/bash
            read -r line
            echo '\(Self.reply)'
            exit 64
            """)
        defer { run.cleanUp() }
        try run.send(Self.request)
        // The input stays open from here on.
        #expect(run.waitForExit(), "the recorder kept running after its helper exited, and was killed")
        #expect(run.process.terminationStatus == 64)
        #expect(run.output() == Self.reply + "\n", "its output did not close after the reply")
        let end = try #require(run.end(), "no end record")
        #expect(end["exit"] as? Int == 64)
        #expect(end["signal"] is NSNull)
        #expect(end["inputEnded"] as? Bool == false)
        #expect(end["signalsForwarded"] as? [String] == [])
        #expect(run.log("sent") == Self.request + "\n")
        #expect(run.log("received") == Self.reply + "\n")
    }

    /// A client that ends its server with a signal reaches lamp-mcp through
    /// the recorder, which says so in the end record and exits as lamp-mcp
    /// died.
    @Test func asignalToTheRecorderIsPassedOnAndRecorded() throws {
        let run = try RecorderRun(helper: """
            #!/bin/bash
            read -r line
            echo '\(Self.reply)'
            cat > /dev/null
            """)
        defer { run.cleanUp() }
        try run.send(Self.request)
        try #require(run.waitForLine(), "no reply")
        kill(run.process.processIdentifier, SIGTERM)
        #expect(run.waitForExit(), "the recorder kept running after the signal, and was killed")
        #expect(run.process.terminationStatus == 128 + SIGTERM)
        let end = try #require(run.end(), "no end record")
        #expect(end["exit"] is NSNull)
        #expect(end["signal"] as? Int == Int(SIGTERM))
        #expect(end["inputEnded"] as? Bool == false)
        #expect(end["signalsForwarded"] as? [String] == ["SIGTERM"])
    }
}

/// One recorder process, its output read on a thread of its own.
final class RecorderRun: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let outputPipe = Pipe()
    private let directory: URL
    private let logs: URL
    private let lock = NSLock()
    private var collected = Data()
    private let exited = DispatchSemaphore(value: 0)
    private let lineArrived = DispatchSemaphore(value: 0)
    private let outputEnded = DispatchSemaphore(value: 0)
    /// Far longer than any of these runs takes, and short enough that a hang
    /// fails the test rather than the suite's time.
    private static let bound = DispatchTimeInterval.seconds(30)

    init(helper: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-check-recorder-\(UUID().uuidString)", isDirectory: true)
        logs = directory.appendingPathComponent("log", isDirectory: true)
        let home = directory.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let helperURL = directory.appendingPathComponent("helper")
        try Data(helper.utf8).write(to: helperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/check-mcp-clients.py")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-B", script.path, "--record", logs.path, helperURL.path, home.path, "--"]
        process.standardInput = input
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
        let reading = outputPipe.fileHandleForReading
        Thread.detachNewThread { [self] in
            while true {
                let data = reading.availableData
                if data.isEmpty { break }
                lock.withLock { collected.append(data) }
                if data.contains(0x0A) { lineArrived.signal() }
            }
            outputEnded.signal()
        }
    }

    func send(_ line: String) throws {
        // A write to a reader that has gone throws EPIPE rather than ending
        // this whole test process with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Whether the recorder exited within the bound. If not, it is killed,
    /// so the run still ends.
    func waitForExit() -> Bool {
        if exited.wait(timeout: .now() + Self.bound) == .success { return true }
        kill(process.processIdentifier, SIGKILL)
        exited.wait()
        return false
    }

    func waitForLine() -> Bool {
        lineArrived.wait(timeout: .now() + Self.bound) == .success
    }

    /// Everything the recorder wrote, once its output has closed; nil if it
    /// did not close within the bound.
    func output() -> String? {
        guard outputEnded.wait(timeout: .now() + Self.bound) == .success else { return nil }
        return lock.withLock { String(decoding: collected, as: UTF8.self) }
    }

    func end() -> [String: Any]? {
        let url = logs.appendingPathComponent("end.\(process.processIdentifier).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func log(_ direction: String) -> String? {
        let url = logs.appendingPathComponent("\(direction).\(process.processIdentifier).jsonl")
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    func cleanUp() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            exited.wait()
        }
        try? input.fileHandleForWriting.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
