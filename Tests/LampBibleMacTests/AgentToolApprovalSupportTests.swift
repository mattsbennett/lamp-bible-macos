import Foundation
import Testing
@testable import LampBibleMacSupport

struct AgentToolApprovalSupportTests {
    private func payload(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func json(_ data: Data) -> NSDictionary? {
        (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
    }

    @Test func aRequestReadsOnlyTheDocumentedFields() throws {
        let request = try #require(AgentToolApprovalRequest(id: "a", hookPayload: payload([
            "session_id": "s",
            "hook_event_name": "PermissionRequest",
            "tool_name": "Bash",
            "tool_input": ["command": "ls -la", "description": "List files"],
            "permission_suggestions": [],
            "some_future_field": true,
        ])))
        #expect(request.toolName == "Bash")
        #expect(request.toolInputJSON == #"{"command":"ls -la","description":"List files"}"#)
        #expect(AgentToolApprovalRequest(id: "b", hookPayload: payload(["tool_input": [:]])) == nil)
        #expect(AgentToolApprovalRequest(id: "c", hookPayload: Data("not json".utf8)) == nil)
    }

    @Test func decisionsTakeTheDocumentedShape() {
        #expect(json(AgentToolApprovalAnswer.allow.hookOutput) == [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": ["behavior": "allow"],
            ],
        ])
        let deny = json(AgentToolApprovalAnswer.deny.hookOutput)
        let decision = (deny?["hookSpecificOutput"] as? NSDictionary)?["decision"] as? NSDictionary
        #expect(decision?["behavior"] as? String == "deny")
        #expect((decision?["message"] as? String)?.isEmpty == false)
    }

    @Test func theSettingsAddOneHookForEveryTool() throws {
        let channel = AgentToolApprovalChannel(directory: URL(fileURLWithPath: "/tmp/lamp approvals/run"))
        let settings = try #require(json(Data(ClaudePermissionHook.settingsJSON(for: channel).utf8)))
        let groups = try #require((settings["hooks"] as? NSDictionary)?["PermissionRequest"] as? [NSDictionary])
        #expect(groups.count == 1)
        // No matcher: every tool that needs permission is asked about.
        #expect(groups[0]["matcher"] == nil)
        let hook = try #require((groups[0]["hooks"] as? [NSDictionary])?.first)
        #expect(hook["type"] as? String == "command")
        #expect(hook["timeout"] as? Int == 600)
        #expect((hook["command"] as? String)?.contains("'/tmp/lamp approvals/run'") == true)
    }

    @Test func answeredRequestsAreNoLongerPending() throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        try payload(["tool_name": "WebFetch", "tool_input": ["url": "https://example.com"]])
            .write(to: channel.directory.appendingPathComponent("request-one.json"))
        try Data("{".utf8).write(to: channel.directory.appendingPathComponent(".request.half"))
        #expect(channel.pendingRequests().map(\.id) == ["one"])
        try channel.answer("one", with: .deny)
        #expect(channel.pendingRequests().isEmpty)
    }

    @Test func alwaysAllowOffersClaudeCodesOwnRuleForThisWritingAlone() throws {
        let suggested = try #require(AgentToolApprovalRequest(id: "a", hookPayload: payload([
            "tool_name": "Bash",
            "tool_input": ["command": "npm run build"],
            "permission_suggestions": [
                ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
                [
                    "type": "addRules",
                    "rules": [["toolName": "Bash", "ruleContent": "npm run *"]],
                    "behavior": "allow",
                    "destination": "session",
                ],
            ],
        ]))?.alwaysAllowRule)
        #expect(suggested.ruleText == "Bash(npm run *)")
        #expect(suggested.rules == ["Bash(npm run *)"])
        #expect(suggested.description == "running any command that starts with “npm run”")

        // Allowed now and for the rest of this run, and nothing written by
        // Claude Code: the lasting rule is Lamp's to keep, outside the
        // workspace.
        let output = json(AgentToolApprovalAnswer.alwaysAllow(suggested).hookOutput)
        let decision = (output?["hookSpecificOutput"] as? NSDictionary)?["decision"] as? NSDictionary
        #expect(decision?["behavior"] as? String == "allow")
        let update = try #require((decision?["updatedPermissions"] as? [NSDictionary])?.first)
        #expect(update["destination"] as? String == "session")
        #expect(update["type"] as? String == "addRules")
    }

    /// Kept by writing, in Lamp's own file, and handed to the next run.
    @Test func alwaysAllowRulesAreKeptByWritingOutsideTheWorkspace() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let one = URL(fileURLWithPath: "/tmp/library/AgentWorkspaces/Writing/one")
        let two = URL(fileURLWithPath: "/tmp/library/AgentWorkspaces/Writing/two")
        try AgentToolAllowRules.add(["Bash(sw_vers)"], for: one, in: file)
        try AgentToolAllowRules.add(["Bash(sw_vers)", "WebSearch"], for: one, in: file)
        #expect(AgentToolAllowRules.rules(for: one, in: file) == ["Bash(sw_vers)", "WebSearch"])
        #expect(AgentToolAllowRules.rules(for: two, in: file).isEmpty)

        let channel = AgentToolApprovalChannel(directory: URL(fileURLWithPath: "/tmp/run"))
        let settings = try #require(json(Data(ClaudePermissionHook.settingsJSON(
            for: channel, allowing: AgentToolAllowRules.rules(for: one, in: file)
        ).utf8)))
        #expect((settings["permissions"] as? NSDictionary)?["allow"] as? [String] == ["Bash(sw_vers)", "WebSearch"])
        // None kept, none given.
        #expect(json(Data(ClaudePermissionHook.settingsJSON(for: channel).utf8))?["permissions"] == nil)
        // And taken back, as the person asks.
        try AgentToolAllowRules.remove("Bash(sw_vers)", for: one, in: file)
        #expect(AgentToolAllowRules.rules(for: one, in: file) == ["WebSearch"])
    }

    @Test func withoutASuggestionOnlyANarrowRuleIsOffered() {
        func rule(_ tool: String, _ input: [String: Any]) -> String? {
            AgentToolApprovalRequest(id: "x", hookPayload: payload(["tool_name": tool, "tool_input": input]))?
                .alwaysAllowRule?.ruleText
        }
        #expect(rule("Bash", ["command": "sw_vers -productVersion"]) == "Bash(sw_vers -productVersion)")
        #expect(rule("Bash", ["command": "echo a\necho b"]) == nil)
        // In a rule a `*` is a wildcard, so the exact command can't be saved.
        #expect(rule("Bash", ["command": "rm *.tmp"]) == nil)
        #expect(rule("WebFetch", ["url": "https://www.esv.org/John+3/"]) == "WebFetch(domain:www.esv.org)")
        #expect(rule("WebSearch", ["query": "grace"]) == "WebSearch")
        #expect(rule("mcp__notes__save", [:]) == "mcp__notes__save")
        // A rule for every write would be far broader than the one asked about.
        #expect(rule("Write", ["file_path": "/tmp/a.md", "content": "x"]) == nil)
    }

    @Test func aSuggestionTooBroadToSayPlainlyIsNotOffered() throws {
        func offered(_ suggestion: [String: Any], command: String = "git status") -> AgentToolAlwaysAllowRule? {
            AgentToolApprovalRequest(id: "x", hookPayload: payload([
                "tool_name": "Bash",
                "tool_input": ["command": command],
                "permission_suggestions": [suggestion],
            ]))?.alwaysAllowRule
        }
        func addRules(_ rules: [[String: Any]]) -> [String: Any] {
            ["type": "addRules", "rules": rules, "behavior": "allow", "destination": "localSettings"]
        }
        // Every command, which would read as the single word "Bash": the
        // exact command is offered instead.
        let everything = try #require(offered(addRules([["toolName": "Bash"]])))
        #expect(everything.ruleText == "Bash(git status)")
        #expect(everything.description == "running “git status”")
        // A wildcard before the end isn't a prefix and isn't offered.
        #expect(offered(addRules([["toolName": "Bash", "ruleContent": "* --version"]]))?.ruleText == "Bash(git status)")
        #expect(offered(addRules([["toolName": "Edit", "ruleContent": "/**"]]))?.ruleText == "Bash(git status)")

        // Several narrow rules are each said.
        let two = try #require(offered(addRules([
            ["toolName": "Bash", "ruleContent": "git status:*"],
            ["toolName": "WebFetch", "ruleContent": "domain:github.com"],
        ])))
        #expect(two.description
            == "running any command that starts with “git status” and fetching pages from github.com")

        #expect(AgentToolAlwaysAllowRule.plainDescription(of: ["toolName": "mcp__lamp__read_passage"])
            == "using read_passage from lamp")
        #expect(AgentToolAlwaysAllowRule.plainDescription(of: ["toolName": "mcp__lamp__*"]) == nil)
        #expect(AgentToolAlwaysAllowRule.plainDescription(of: ["toolName": "Write"]) == nil)
        // A folder's path covers all of it, with no wildcard to show.
        #expect(AgentToolAlwaysAllowRule.plainDescription(of: ["toolName": "Edit", "ruleContent": "~/Documents"]) == nil)
        #expect(AgentToolAlwaysAllowRule.plainDescription(of: ["toolName": "Read", "ruleContent": "notes.md"]) == nil)
    }

    @Test func aStaleOrUnreadableRequestIsNeverShown() throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        let stale = channel.directory.appendingPathComponent("request-stale.json")
        try payload(["tool_name": "Bash", "tool_input": ["command": "ls"]]).write(to: stale)
        try FileManager.default.setAttributes(
            [.creationDate: Date().addingTimeInterval(-700)],
            ofItemAtPath: stale.path
        )
        try Data("garbled".utf8).write(to: channel.directory.appendingPathComponent("request-garbled.json"))

        #expect(channel.pendingRequests().isEmpty)
        // The unreadable one was refused at once rather than left to time out.
        let refusal = try Data(contentsOf: channel.directory.appendingPathComponent("answer-garbled.json"))
        #expect(refusal == AgentToolApprovalAnswer.deny.hookOutput)
        // A request its hook has taken back can't be answered.
        #expect(throws: AgentToolApprovalChannel.AnswerError.self) {
            try channel.answer("gone", with: .allow)
        }
    }

    @Test func fileCardsShowWhatWouldBeWritten() {
        func detail(_ tool: String, _ input: [String: Any]) -> String? {
            AgentToolApprovalRequest(id: "x", hookPayload: payload(["tool_name": tool, "tool_input": input]))
                .map(AgentToolApprovalSummary.of)?.detail
        }
        #expect(detail("Write", ["file_path": "/w/notes.md", "content": "Grace upon grace."])
            == "/w/notes.md\n\nGrace upon grace.")
        #expect(detail("Edit", ["file_path": "/w/notes.md", "old_string": "law", "new_string": "grace"])
            == "/w/notes.md\n\nReplace:\nlaw\n\nWith:\ngrace")
        let long = String(repeating: "a", count: 900)
        #expect(detail("Write", ["file_path": "/w/x", "content": long])?.hasSuffix("…") == true)
    }

    @Test func theHookTakesItsRequestBackWhenTheWaitEnds() async throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        try await withHook(channel, payload: payload(["tool_name": "Bash", "tool_input": ["command": "ls"]]), waitSeconds: 1) { hook in
            // Given a second's wait, it ends; left to its default it would
            // wait 580. Not timed against the clock, which a loaded machine
            // stretches: the deadline only catches a hook that ignores its
            // wait, and ends it, so the read below can't sit out its wait.
            try await waitForExit(hook, within: .seconds(30))
            #expect(hook.output.fileHandleForReading.readDataToEndOfFile().isEmpty)
            let left = try FileManager.default.contentsOfDirectory(atPath: channel.directory.path)
            #expect(!left.contains { $0.hasPrefix("request-") })
        }
    }

    /// A hook still running when the test would go on: past its deadline,
    /// or with its group not gone after it was ended.
    private struct HookStillRunning: Error, CustomStringConvertible {
        let description: String
    }

    /// The hook as Claude Code runs it: payload on standard input, decision
    /// on standard output.
    private final class Hook {
        let process = Process()
        let output = Pipe()
        /// Whether `end()` has seen the group gone: its number is then no
        /// longer the hook's, so it is never signalled again.
        private var ended = false

        /// Ends the hook and every process in its group: Foundation starts
        /// each process in a group of its own, so the group is the shell
        /// and its sleep. The group is killed whether or not the shell
        /// still runs, since a child that outlives the shell holds the
        /// output open (Codex, round 2), and killed again each time it is
        /// looked at, so a child the shell was starting as the first kill
        /// came is not missed. Returns once the shell is collected and the
        /// group is gone, and throws if they could not be seen to go: what
        /// follows reads the output to its end, which would wait on them.
        ///
        /// Looked at between sleeps that let the thread go, and never with
        /// `waitUntilExit`, which held a run's main thread with the hook
        /// already gone, and every main-actor test after it. Counted, and
        /// given up on after a few seconds, so a group that never goes
        /// fails the test that asks rather than holding it; a cancel only
        /// cuts the sleeps short.
        ///
        /// Once it has seen the group gone, a later call does nothing
        /// (Codex, round 3). The kill that first finds it gone can still
        /// reach a group given that number after Foundation collected the
        /// shell and its last child went, a few milliseconds before: the
        /// numbers would have to come round in that time, and Foundation
        /// collects the shell itself, so the number can't be held.
        func end() async throws {
            if ended { return }
            let group = process.processIdentifier
            for _ in 0..<500 {
                // Fails once no process is left in the group, a zombie included.
                let left = kill(-group, SIGKILL) == 0
                if !left, !process.isRunning {
                    ended = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            throw HookStillRunning(description: "the hook's processes were still there after it was ended")
        }
    }

    /// Runs the hook for `body`, and ends it when `body` returns or throws,
    /// so a test that fails before its hook is done leaves nothing behind.
    /// Its errors go to `/dev/null`, not to the test process's standard
    /// error: a hook left waiting would hold that open, and `swift test`
    /// with it, until its wait ran out.
    private func withHook<T>(
        _ channel: AgentToolApprovalChannel,
        payload: Data,
        waitSeconds: Int = ClaudePermissionHook.waitSeconds,
        command: String? = nil,
        _ body: (Hook) async throws -> T
    ) async throws -> T {
        let hook = Hook()
        hook.process.executableURL = URL(fileURLWithPath: "/bin/sh")
        hook.process.arguments = ["-c", command ?? ClaudePermissionHook.command(for: channel, waitSeconds: waitSeconds)]
        let input = Pipe()
        hook.process.standardInput = input
        hook.process.standardOutput = hook.output
        hook.process.standardError = FileHandle.nullDevice
        try hook.process.run()
        let outcome: Result<T, any Error>
        do {
            input.fileHandleForWriting.write(payload)
            try input.fileHandleForWriting.close()
            outcome = .success(try await body(hook))
        } catch {
            outcome = .failure(error)
        }
        var ending: (any Error)?
        do { try await hook.end() } catch { ending = error }
        let value = try outcome.get()
        if let ending { throw ending }
        return value
    }

    private func waitForRequest(in channel: AgentToolApprovalChannel) async throws -> AgentToolApprovalRequest {
        for _ in 0..<100 {
            if let request = channel.pendingRequests().first { return request }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CancellationError()
    }

    /// Waits for the hook to end, then ends whatever is left of it. Past
    /// the deadline it ends the hook and throws, so the test stops there:
    /// what follows would read what it never wrote, or wait on a mark it
    /// never made (Codex, round 2).
    private func waitForExit(_ hook: Hook, within deadline: Duration = .seconds(5)) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: deadline)
        while hook.process.isRunning, clock.now < end {
            try await Task.sleep(for: .milliseconds(50))
        }
        let finished = !hook.process.isRunning
        try await hook.end()
        if !finished {
            throw HookStillRunning(description: "the hook was still running at its deadline")
        }
    }

    @Test func theHookPrintsTheDecisionLampWrites() async throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        try await withHook(channel, payload: payload([
            "tool_name": "Bash",
            "tool_input": ["command": "echo 'hi'"],
        ])) { hook in
            let request = try await waitForRequest(in: channel)
            #expect(AgentToolApprovalSummary.of(request) == .init(title: "Run a command", detail: "echo 'hi'"))

            #expect(!channel.waitUntilTaken(request.id, seconds: 0.1))
            try channel.answer(request.id, with: .allow)
            // Once: another pane's answer after it is refused, not written over.
            #expect(throws: AgentToolApprovalChannel.AnswerError.alreadyAnswered) { try channel.answer(request.id, with: .deny) }
            try await waitForExit(hook)
            #expect(hook.process.terminationStatus == 0)
            #expect(hook.output.fileHandleForReading.readDataToEndOfFile() == AgentToolApprovalAnswer.allow.hookOutput)
            // It marks what it took, so Lamp keeps a rule only for an answer
            // that was heard, and only if it is the one that was. Marked
            // before it exits, so looked at once, with no wait.
            #expect(channel.waitUntilTaken(request.id, seconds: 0))
            #expect(channel.waitUntilTaken(request.id, answer: .allow, seconds: 0))
            #expect(!channel.waitUntilTaken(request.id, answer: .deny, seconds: 0))
        }
    }

    @Test func aHookPastItsDeadlineIsEndedAndStopsTheTest() async throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        try await withHook(channel, payload: payload(["tool_name": "Bash", "tool_input": ["command": "ls"]])) { hook in
            _ = try await waitForRequest(in: channel)
            // Waiting on the person, it can't be done within no time at all.
            await #expect(throws: HookStillRunning.self) { try await waitForExit(hook, within: .zero) }
            #expect(!hook.process.isRunning, "ended before the wait threw")
        }
    }

    /// A child that outlives the hook's shell, holding its output open, is
    /// ended with it, so reading that output to its end can't wait on it.
    @Test func aChildThatOutlivesTheHooksShellIsEndedWithIt() async throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        var group: pid_t = 0
        defer { if group > 0, kill(-group, 0) == 0 { kill(-group, SIGKILL) } }  // what a broken end would leave
        try await withHook(channel, payload: Data(), command: "/bin/sleep 600 & exit 0") { hook in
            group = hook.process.processIdentifier
            try await waitForExit(hook, within: .seconds(30))
            // Asked before the read below, which a child left would hold for its ten minutes.
            try #require(kill(-group, 0) != 0, "the shell's child outlived the hook's end")
            #expect(hook.output.fileHandleForReading.readDataToEndOfFile().isEmpty)
        }
    }

    @Test func theHookGivesNoDecisionOnceLampStopsListening() async throws {
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        try await withHook(channel, payload: payload(["tool_name": "WebSearch", "tool_input": ["query": "x"]])) { hook in
            _ = try await waitForRequest(in: channel)

            channel.close()
            try await waitForExit(hook)
            #expect(hook.process.terminationStatus == 0)
            #expect(hook.output.fileHandleForReading.readDataToEndOfFile().isEmpty)
        }
    }

    /// A test that fails while its hook waits on the person leaves no
    /// process behind, and none holding the test process's standard error,
    /// which `swift test` reads to its end.
    @Test func aHookEndsWithATestThatFailsWhileItWaits() async throws {
        struct Failed: Error {}
        let channel = try AgentToolApprovalChannel.makeForRun()
        defer { channel.close() }
        var started: Process?
        var errors: String?
        await #expect(throws: Failed.self) {
            try await withHook(channel, payload: payload(["tool_name": "Bash", "tool_input": ["command": "ls"]])) { hook in
                started = hook.process
                _ = try await waitForRequest(in: channel)
                errors = openFile(2, of: hook.process.processIdentifier)
                throw Failed()
            }
        }
        let process = try #require(started)
        let group = process.processIdentifier
        let left = process.isRunning || kill(-group, 0) == 0
        #expect(!left, "the hook outlived its test")
        if left { kill(-group, SIGKILL) }
        let null = open("/dev/null", O_RDONLY)
        defer { close(null) }
        #expect(errors != nil && errors == openFile(null, of: getpid()),
                "the hook's standard error is \(errors ?? "unknown"), not /dev/null")
    }

    /// What a process's descriptor is open on: a file by its device and
    /// number, or a pipe by its two ends.
    private func openFile(_ descriptor: Int32, of pid: pid_t) -> String? {
        var vnode = vnode_fdinfowithpath()
        let vnodeSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        if proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &vnode, vnodeSize) == vnodeSize {
            return "file \(vnode.pvip.vip_vi.vi_stat.vst_dev):\(vnode.pvip.vip_vi.vi_stat.vst_ino)"
        }
        var pipe = pipe_fdinfo()
        let pipeSize = Int32(MemoryLayout<pipe_fdinfo>.size)
        if proc_pidfdinfo(pid, descriptor, PROC_PIDFDPIPEINFO, &pipe, pipeSize) == pipeSize {
            let ends = [pipe.pipeinfo.pipe_handle, pipe.pipeinfo.pipe_peerhandle].sorted()
            return "pipe \(ends[0]):\(ends[1])"
        }
        return nil
    }

    @Test func summariesNameWhatDecidesIt() {
        func summary(_ tool: String, _ input: String) -> AgentToolApprovalSummary {
            .of(AgentToolApprovalRequest(id: "x", toolName: tool, toolInputJSON: input))
        }
        #expect(summary("WebFetch", #"{"url":"https://example.com","prompt":"p"}"#)
            == .init(title: "Fetch a web page", detail: "https://example.com"))
        #expect(summary("mcp__my_server__look_up", #"{"term":"grace"}"#)
            == .init(title: "Use look_up from my_server", detail: #"{"term":"grace"}"#))
        #expect(summary("Bash", "{}") == .init(title: "Run a command", detail: nil))
        #expect(summary("Unheard", #"{"a":1}"#) == .init(title: "Use Unheard", detail: #"{"a":1}"#))
    }
}
