import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

struct AgentChatSupportTests {
    @Test func parsesCodexSessionAndFinalMessage() {
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"thread.started","thread_id":"codex-session"}"#,
                provider: .codex
            ) == [.sessionStarted("codex-session")]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"item.completed","item":{"type":"agent_message","text":"Updated the draft."}}"#,
                provider: .codex
            ) == [.finalText("Updated the draft.")]
        )
    }

    @Test func parsesClaudeStreamingAndResultEvents() {
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"system","subtype":"init","session_id":"claude-session"}"#,
                provider: .claude
            ) == [.sessionStarted("claude-session")]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"Hello"}}}"#,
                provider: .claude
            ) == [.textFragment("Hello")]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"result","session_id":"claude-session","is_error":false,"result":"Hello there"}"#,
                provider: .claude
            ) == [.sessionStarted("claude-session"), .finalText("Hello there")]
        )
    }

    /// How a Claude run reports what it is doing, so a pane can show its steps
    /// rather than a spinner. These lines are the shapes a real
    /// `claude -p --output-format stream-json --include-partial-messages` run
    /// emits; a tool call's input arrives whole in the finished assistant
    /// message, which is before the call runs.
    @Test func parsesClaudeProgressEvents() {
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"mcp__lamp__read_passage","input":{}}}}"#,
                provider: .claude
            ) == [.activity(.toolStarted(name: "mcp__lamp__read_passage"))]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__lamp__read_passage","input":{"reference":"Psalm 22:1","translation_ids":["KJVs","LXX","Brenton"],"include_annotations":true}}]}}"#,
                provider: .claude
            ) == [.activity(.tool(
                name: "mcp__lamp__read_passage",
                summary: "Psalm 22:1 · KJVs, LXX, Brenton"
            ))]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"1\tIn the beginning"}]}}"#,
                provider: .claude
            ) == [.activity(.toolFinished)]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}"#,
                provider: .claude
            ) == [.activity(.writing)]
        )
    }

    /// Thinking is reported as happening, never as text. The blocks arrive
    /// with `thinking` empty and only a signature, so the estimate is all
    /// there is to say about them — a parser that offered the text would be
    /// offering an empty string.
    @Test func reportsThinkingWithoutClaimingToKnowIt() {
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}}"#,
                provider: .claude
            ) == [.activity(.thinking(estimatedTokens: nil))]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"","estimated_tokens":50}}}"#,
                provider: .claude
            ) == [.activity(.thinking(estimatedTokens: 50))]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"system","subtype":"thinking_tokens","estimated_tokens":120,"session_id":"s"}"#,
                provider: .claude
            ) == [.sessionStarted("s"), .activity(.thinking(estimatedTokens: 120))]
        )
    }

    /// Thinking deltas carry an estimate only sometimes, and a line that took
    /// each one at face value would flicker between a count and none while a
    /// single thinking block ran.
    @Test func keepsAthinkingEstimateThroughDeltasThatOmitIt() {
        let counted = AgentChatActivity.thinking(estimatedTokens: 50)
        #expect(counted.succeeded(by: .thinking(estimatedTokens: nil)) == counted)
        #expect(
            counted.succeeded(by: .thinking(estimatedTokens: 219))
                == .thinking(estimatedTokens: 219)
        )
        #expect(counted.succeeded(by: .writing) == .writing)
        // Nothing is kept across a different kind of step, or from no count.
        #expect(
            AgentChatActivity.writing.succeeded(by: .thinking(estimatedTokens: nil))
                == .thinking(estimatedTokens: nil)
        )
        #expect(
            AgentChatActivity.thinking(estimatedTokens: nil)
                .succeeded(by: .thinking(estimatedTokens: nil)) == .thinking(estimatedTokens: nil)
        )
    }

    @Test func namesAtoolAsApersonReadsIt() {
        #expect(
            AgentChatToolDescription.label(for: "mcp__lamp__read_commentary") == "read_commentary"
        )
        #expect(AgentChatToolDescription.label(for: "Read") == "Read")
        #expect(AgentChatToolDescription.label(for: "mcp__") == "mcp__")
    }

    /// A progress line says where a call is looking and never what it carries.
    /// A tool input can hold a whole draft, and a line under the header is not
    /// the place to put one.
    @Test func summarisesOnlyWhereAcallIsLooking() {
        #expect(AgentChatToolDescription.summary(of: [
            "reference": "John 1:1-2", "translation_ids": ["KJVs", "BSBs"],
        ]) == "John 1:1-2 · KJVs, BSBs")
        #expect(AgentChatToolDescription.summary(of: ["keys": ["H430", "H1254"]]) == "H430, H1254")
        #expect(AgentChatToolDescription.summary(of: ["day": 12]) == "12")
        #expect(AgentChatToolDescription.summary(of: [
            "file_path": "/tmp/draft.md",
            "content": "a whole draft, which no progress line should show",
        ]) == "/tmp/draft.md")
        // A long path keeps its end: the file's name is what identifies it.
        #expect(AgentChatToolDescription.summary(of: [
            "file_path": "/private/tmp/claude-501/-Users-someone-Documents-Personal-Repos-"
                + "lamp-bible-macos/a-session-id/scratchpad/streamtest/fact.txt",
        ]) == "…/streamtest/fact.txt")
        #expect(AgentChatToolDescription.summary(of: ["content": "only content"]) == nil)
        #expect(AgentChatToolDescription.summary(of: [:]) == nil)
        #expect(AgentChatToolDescription.summary(of: nil) == nil)
        #expect(AgentChatToolDescription.summary(of: [
            "module_ids": ["a", "b", "c", "d", "e", "f"],
        ]) == "a, b, c, d, …")

        // A query of several lines is one line, cut to a length that fits.
        let shown = AgentChatToolDescription.summary(of: [
            "query": "first line\nthen " + String(repeating: "word ", count: 40),
        ])
        #expect(shown?.count == 72)
        #expect(shown?.contains("\n") == false)
        #expect(shown?.hasSuffix("…") == true)
    }

    /// A line arrives in however many pieces the pipe gives it, and a
    /// multi-byte character can be split between two of them: decoding a
    /// chunk on its own would cut a JSON line in half and mangle a Greek word.
    @Test func readsWholeLinesOutOfChunksThatSplitThem() {
        var reader = AgentChatLineReader()
        #expect(reader.lines(from: Data("{\"a\":1}\n{\"b\"".utf8)) == [#"{"a":1}"#])
        #expect(reader.lines(from: Data(":2}\n".utf8)) == [#"{"b":2}"#])
        #expect(reader.lines(from: Data()) == [])
        #expect(reader.flush() == nil)

        let greek = Array("Ὁ Θεός".utf8)
        var halved = AgentChatLineReader()
        #expect(halved.lines(from: Data(greek[0..<2])) == [])
        #expect(halved.lines(from: Data(greek[2...]) + Data("\n".utf8)) == ["Ὁ Θεός"])

        // A last line with no newline on the end of it is still a line.
        var unfinished = AgentChatLineReader()
        #expect(unfinished.lines(from: Data("tail".utf8)) == [])
        #expect(unfinished.flush() == "tail")
        #expect(unfinished.flush() == nil)

        // Blank lines and carriage returns are not lines.
        var blanks = AgentChatLineReader()
        #expect(blanks.lines(from: Data("\n\r\n{\"c\":3}\r\n".utf8)) == [#"{"c":3}"#])
    }

    /// What a run was doing is shown while it runs and read as nothing when it
    /// is over: the reply is still the text the run finished with, and the
    /// progress events in between change neither it nor the session.
    @Test func asummaryIgnoresWhatTheRunWasDoing() {
        let output = [
            #"{"type":"system","subtype":"init","session_id":"s1"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}}"#,
            #"{"type":"system","subtype":"thinking_tokens","estimated_tokens":50}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"mcp__lamp__read_passage","input":{}}}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":"x"}]}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"John 1:1 "}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"says this."}}}"#,
            #"{"type":"result","session_id":"s1","is_error":false,"result":"John 1:1 says this."}"#,
        ].joined(separator: "\n")

        let summary = AgentChatRunSummary.summarize(output: output, provider: .claude)
        #expect(summary.sessionID == "s1")
        #expect(summary.response == "John 1:1 says this.")
        #expect(summary.failure == nil)
    }

    @Test func parsesOpenCodeTextAndNestedErrors() {
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"text","sessionID":"ses_123","part":{"type":"text","text":"Done."}}"#,
                provider: .openCode
            ) == [.sessionStarted("ses_123"), .textFragment("Done.")]
        )
        #expect(
            AgentChatWireParser.parse(
                #"{"type":"error","error":{"data":{"message":"No provider configured"}}}"#,
                provider: .openCode
            ) == [.failure("No provider configured")]
        )
    }

    /// OpenCode's free models refuse a reader chat as if a limit were
    /// reached; the reader is told what will actually help. A writing chat
    /// keeps OpenCode's own words, since there the limit may be real.
    @Test func openCodesFreeRefusalOfAReaderChatSaysWhatHelps() {
        let line = #"{"type":"error","sessionID":"ses_1","error":{"type":"provider.free-limit","message":"Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.","status":429}}"#
        let readerFailure = AgentChatRunDisposition.of(
            output: line, exitCode: 1, launchError: nil, wasStopped: false,
            provider: .openCode, providerName: "OpenCode", readOnly: true
        )
        #expect(readerFailure == .failed(AgentChatWireParser.openCodeFreeReaderRefusal))
        #expect(AgentChatRunDisposition.of(
            output: line, exitCode: 1, launchError: nil, wasStopped: false,
            provider: .openCode, providerName: "OpenCode"
        ) == .failed("Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models."))
        #expect(AgentChatWireParser.parse(line, provider: .openCode, readOnly: true)
            == [.sessionStarted("ses_1"), .failure(AgentChatWireParser.openCodeFreeReaderRefusal)])
        #expect(AgentChatWireParser.parse(line, provider: .openCode)
            == [.sessionStarted("ses_1"), .failure("Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.")])
        let otherError = #"{"type":"error","error":{"type":"provider.auth","message":"No provider configured"}}"#
        #expect(AgentChatWireParser.parse(otherError, provider: .openCode, readOnly: true)
            == [.failure("No provider configured")])
    }

    @Test func ignoresNonJSONProgressOutput() {
        #expect(AgentChatWireParser.parse("Working…", provider: .codex).isEmpty)
    }

    @Test(arguments: [
        "Not logged in · Please run /login",
        "{\"type\":\"error\",\"message\":\"unexpected status 401 Unauthorized: Missing bearer or basic authentication in header\"}",
        "Do you trust the files in this folder?",
        "0 credentials found. Run `opencode auth login`.",
    ])
    func recognizesOutputThatOnlyAnInteractiveSessionCanAnswer(output: String) {
        #expect(AgentChatSetupRequirement.isIndicated(in: output))
    }

    @Test(arguments: [
        "The model returned an empty response.",
        "rate limit exceeded; try again in 30 seconds",
        "Error: ENOENT: no such file or directory, open 'draft.md'",
    ])
    func leavesOrdinaryFailuresAlone(output: String) {
        #expect(!AgentChatSetupRequirement.isIndicated(in: output))
    }

    // MARK: - Reading a failure for a setup problem

    /// Said outright: the phrase is there, so the pane can name it.
    @Test func wordingThatNamesAPromptIsCalledASetupProblem() {
        let verdict = AgentChatSetupRequirement.verdict(
            output: "Not logged in · Please run /login",
            failure: "claude exited with status 1.",
            sessionID: nil,
            exitCode: 1
        )
        #expect(verdict == .indicated)
    }

    /// The case this exists for: a provider reworded its prompt, so nothing
    /// matches, but the run still died before it started a session.
    @Test func aFailureWithNoSessionIsTreatedAsAPossibleSetupProblem() {
        let verdict = AgentChatSetupRequirement.verdict(
            output: "codex: unrecognised first-run state",
            failure: "codex exited with status 2.",
            sessionID: nil,
            exitCode: 2
        )
        #expect(verdict == .possible)
    }

    /// A provider that started a session was past its prompts, so whatever
    /// went wrong afterwards is not something signing in would fix.
    @Test func aFailureAfterTheSessionStartedIsNotASetupProblem() {
        let verdict = AgentChatSetupRequirement.verdict(
            output: "{\"type\":\"error\",\"message\":\"rate limit exceeded\"}",
            failure: "rate limit exceeded",
            sessionID: "d149f2cc",
            exitCode: 1
        )
        #expect(verdict == .none)
    }

    @Test func aRunThatEndedCleanlyIsNotASetupProblem() {
        let verdict = AgentChatSetupRequirement.verdict(
            output: "", failure: "finished without returning a message.",
            sessionID: nil, exitCode: 0
        )
        #expect(verdict == .none)
    }

    // MARK: - Reading a credential listing

    /// What `opencode auth list` actually prints, box drawing and all.
    private static let openCodeListing = """
        \u{001B}[0m
        ┌  Credentials \u{001B}[90m~/.local/share/opencode/auth.json
        │
        ●  OpenCode Go \u{001B}[90mapi
        │
        └  1 credentials
        """

    @Test func aListingWithCredentialsReadsAsConnected() {
        #expect(AgentProviderCredentialListing.reportedCount(in: Self.openCodeListing) == 1)
        #expect(AgentProviderCredentialListing.describesCredentials(
            output: Self.openCodeListing, exitCode: 0
        ))
    }

    /// The bug this replaced: "10 credentials" contains "0 credential", so
    /// someone with ten providers configured was told to connect.
    @Test(arguments: [10, 20, 100])
    func manyCredentialsStillReadAsConnected(count: Int) {
        let listing = "┌  Credentials\n│\n└  \(count) credentials"
        #expect(AgentProviderCredentialListing.reportedCount(in: listing) == count)
        #expect(AgentProviderCredentialListing.describesCredentials(
            output: listing, exitCode: 0
        ))
    }

    @Test(arguments: ["└  0 credentials", "No credentials found."])
    func anEmptyListingReadsAsNotConnected(listing: String) {
        #expect(AgentProviderCredentialListing.reportedCount(in: listing) == 0)
        #expect(!AgentProviderCredentialListing.describesCredentials(
            output: listing, exitCode: 0
        ))
    }

    /// A listing that says nothing about credentials falls back to the exit
    /// status, which is how every other provider is judged.
    @Test func aListingThatSaysNothingFallsBackToTheExitStatus() {
        #expect(AgentProviderCredentialListing.reportedCount(in: "opencode 1.2.3") == nil)
        #expect(AgentProviderCredentialListing.describesCredentials(
            output: "opencode 1.2.3", exitCode: 0
        ))
        #expect(!AgentProviderCredentialListing.describesCredentials(
            output: "command failed", exitCode: 1
        ))
    }
}

/// What a run says about the account it ran on, and what Lamp does with it.
struct AgentChatAccountTests {
    @Test func claudeSaysWhetherASubscriptionOrAKeyPays() {
        let subscription = #"{"type":"system","subtype":"init","apiKeySource":"none","session_id":"s"}"#
        let key = #"{"type":"system","subtype":"init","apiKeySource":"ANTHROPIC_API_KEY","session_id":"s"}"#
        #expect(AgentChatWireParser.parse(subscription, provider: .claude)
            .contains(.billing(AgentChatBilling(source: "none"))))
        #expect(AgentChatBilling(source: "none").isAPIKey == false)
        #expect(AgentChatBilling(source: "oauth").isAPIKey == false)
        #expect(AgentChatWireParser.parse(key, provider: .claude)
            .contains(.billing(AgentChatBilling(source: "ANTHROPIC_API_KEY"))))
        #expect(AgentChatBilling(source: "ANTHROPIC_API_KEY").isAPIKey)
        #expect(AgentChatBilling(source: "/login managed key").isAPIKey)
    }

    @Test func codexSaysItInItsLoginStatus() {
        #expect(AgentChatBilling.codex(loginStatus: "Logged in using ChatGPT")?.isAPIKey == false)
        #expect(AgentChatBilling.codex(loginStatus: "Logged in using an API key - sk-ab***")?.isAPIKey == true)
        #expect(AgentChatBilling.codex(loginStatus: "Not logged in") == nil)
    }

    // As Claude Code 2.1.327 sent it, undocumented fields and all: only the
    // documented ones are read.
    private let warning = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1795492800,"rateLimitType":"seven_day","utilization":0.75,"overageStatus":"rejected","overageDisabledReason":"out_of_credits","isUsingOverage":false,"surpassedThreshold":0.75,"unifiedWindows":{"seven_day":{"utilization":0.75,"resetsAt":1795492800,"status":"allowed_warning","surpassedThreshold":0.75}},"overageEnabled":true},"uuid":"282fada3-ca8b-48ff-a6a3-233cfa75295a","session_id":"fe6b53c0-6a3a-491e-9c16-6c3e09fb618a"}"#

    @Test func aUsageLimitIsReadFromItsDocumentedFields() throws {
        let events = AgentChatWireParser.parse(warning, provider: .claude)
        let limit = try #require(events.compactMap { event -> AgentChatUsageLimit? in
            if case .usageLimit(let limit) = event { return limit }
            return nil
        }.first)
        #expect(limit.status == .allowedWarning)
        #expect(limit.utilization == 0.75)
        #expect(limit.resetsAt == Date(timeIntervalSince1970: 1795492800))
        #expect(limit.needsCredits == false)
        // The session id it carries still starts the session.
        #expect(events.contains(.sessionStarted("fe6b53c0-6a3a-491e-9c16-6c3e09fb618a")))
    }

    @Test func aRejectionIsSaidPlainlyWithItsReset() {
        let now = Date(timeIntervalSince1970: 1795400000)
        let rejected = AgentChatUsageLimit(
            status: .rejected, resetsAt: now.addingTimeInterval(3600), utilization: 1, needsCredits: false
        )
        let text = AgentChatUsageLimitText.reached(rejected, provider: "Claude", now: now)
        #expect(text.hasPrefix("Claude\u{2019}s usage limit is reached. It resets at "))
        #expect(text.hasSuffix("Lamp stopped the reply rather than leave it waiting."))
        let credits = AgentChatUsageLimit(status: .rejected, resetsAt: nil, utilization: nil, needsCredits: true)
        #expect(AgentChatUsageLimitText.reached(credits, provider: "Claude").contains("usage credits"))
    }

    @Test func onlyAWarningIsWarnedOf() {
        let base = AgentChatUsageLimit(status: .allowed, resetsAt: nil, utilization: 0.2, needsCredits: false)
        #expect(AgentChatUsageLimitText.warning(base, provider: "Claude") == nil)
        let near = AgentChatUsageLimit(status: .allowedWarning, resetsAt: nil, utilization: 0.75, needsCredits: false)
        #expect(AgentChatUsageLimitText.warning(near, provider: "Claude") == "You\u{2019}ve used 75% of a Claude usage limit.")
    }

    @Test func aFailureSaysWhyWhereTheResultDoes() {
        let overloaded = #"{"type":"result","subtype":"error_during_execution","is_error":true,"api_error_status":529,"result":"API Error: Overloaded"}"#
        #expect(AgentChatWireParser.parse(overloaded, provider: .claude).contains(
            .failure("Claude is overloaded right now. Try again in a minute. API Error: Overloaded")
        ))
        let tooLong = #"{"type":"result","is_error":true,"terminal_reason":"prompt_too_long","errors":["Prompt is too long"]}"#
        #expect(AgentChatWireParser.parse(tooLong, provider: .claude).contains(
            .failure("This conversation has grown too long for the model. Start a new chat to carry on. Prompt is too long")
        ))
        // Anything else is left in the provider's words.
        let other = #"{"type":"result","is_error":true,"result":"Something else"}"#
        #expect(AgentChatWireParser.parse(other, provider: .claude).contains(.failure("Something else")))
    }

    @Test func secretsAreTakenOutOfAFailureBeforeItIsKept() {
        // Made up, and put together here rather than written out, so a
        // secret scanner reading the repository has nothing to match.
        let bearer = "not" + "-a-real-" + "token-0000"
        let key = "sk-" + "fake" + String(repeating: "0", count: 16)
        let password = "not" + "-a-" + "password"
        let text = AgentChatSecrets.redacted(
            "401 for Authorization: Bearer \(bearer) with \(key) and api_key=\(password)"
        )
        #expect(!text.contains(bearer))
        #expect(!text.contains(key))
        #expect(!text.contains(password))
        #expect(text.contains("Bearer [redacted]"))
        #expect(text.contains("sk-[redacted]"))
        #expect(text.contains("api_key=[redacted]"))
        // Prose that only mentions a token is left alone.
        #expect(AgentChatSecrets.redacted("Your token expired.") == "Your token expired.")
        let failed = AgentChatRunDisposition.of(
            output: "", exitCode: 1, launchError: "bad key \(key)",
            wasStopped: false, provider: .codex, providerName: "Codex"
        )
        #expect(failed == .failed("bad key sk-[redacted]"))
    }

    // As Claude Code 2.1.327 answered `claude -p /usage`, trimmed.
    private let claudeUsage = """
    You are currently using your subscription to power your Claude Code usage

    Current week (all models): 76% used · resets Nov 23 at 9pm (America/Vancouver)
    Current week (Fable): 16% used · resets Nov 23 at 9pm (America/Vancouver)

    What's contributing to your usage?
    Last 24h · 2103 requests · 11 sessions
      92%  Start fresh when you switch tasks · run /clear
    """

    @Test func claudesUsageLinesAreShownAsWritten() {
        #expect(AgentUsageReading.claude(usageOutput: claudeUsage)?.lines == [
            "Current week (all models): 76% used · resets Nov 23 at 9pm (America/Vancouver)",
            "Current week (Fable): 16% used · resets Nov 23 at 9pm (America/Vancouver)",
        ])
        // An answer in some other shape shows nothing rather than a guess.
        #expect(AgentUsageReading.claude(usageOutput: "Usage is unavailable right now.") == nil)
    }

    @Test func codexsWindowsAreReadFieldByField() throws {
        // The shape codex-cli 0.170.0's app-server answered with.
        let json = #"{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":54,"windowDurationMins":10080,"resetsAt":1795619830},"secondary":{"usedPercent":12.4,"windowDurationMins":300,"resetsAt":1795500000},"credits":{"hasCredits":false},"spendControlReached":false,"planType":"prolite"}}"#
        let result = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let lines = try #require(AgentUsageReading.codex(
            rateLimitsResult: result, now: Date(timeIntervalSince1970: 1795400000)
        )?.lines)
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("Weekly limit: 54% used · resets "))
        #expect(lines[1].hasPrefix("5-hour limit: 12% used · resets "))
        // A schema that has moved on shows nothing.
        #expect(AgentUsageReading.codex(rateLimitsResult: ["limits": [:]]) == nil)
        #expect(AgentUsageReading.codex(rateLimitsResult: ["rateLimits": ["primary": ["used": 5]]]) == nil)
    }

    @Test func openCodeGosWindowsAreReadWhereTheRouteAnswers() throws {
        // The shape of OpenCode's UsageLimits.Info (packages/schema, Oct 2026).
        let json = #"{"location":{"directory":"/tmp"},"data":{"workspace":{"id":"w","usageURL":"https://opencode.ai"},"go":{"rolling":{"percent":30,"limited":false,"resetsAt":1795500000000},"weekly":{"percent":61.6,"limited":false,"resetsAt":1795600000000},"monthly":{"percent":100,"limited":true,"resetsAt":1797000000000}},"budgets":[]}}"#
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let lines = try #require(AgentUsageReading.openCode(
            limitsResponse: object, now: Date(timeIntervalSince1970: 1795400000)
        )?.lines)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("5-hour limit: 30% used · resets "))
        #expect(lines[1].hasPrefix("Weekly limit: 62% used · resets "))
        #expect(lines[2].hasPrefix("Monthly limit: 100% used, reached · resets "))
        // Not signed in to a Console workspace, or no Go plan: nothing.
        #expect(AgentUsageReading.openCode(limitsResponse: ["location": [:], "data": NSNull()]) == nil)
        #expect(AgentUsageReading.openCode(limitsResponse: ["data": ["budgets": []]]) == nil)
    }

    @Test func aClaudeSessionsOwnVariablesAreNotHandedDown() {
        let cleaned = AgentProcessEnvironment.cleaned([
            "CLAUDECODE": "1",
            "CLAUDE_CODE_SESSION_ID": "abc",
            "CLAUDE_CODE_MESSAGING_TOKEN": "t",
            "CLAUDE_CONFIG_DIR": "/Users/x/.claude-work",
            "LAMP_CAPTURE_DIR": "/tmp/capture",
            "PATH": "/usr/bin",
        ])
        #expect(cleaned == [
            "CLAUDE_CONFIG_DIR": "/Users/x/.claude-work",
            "LAMP_CAPTURE_DIR": "/tmp/capture",
            "PATH": "/usr/bin",
        ])
    }

}

/// Antigravity over `agy acp`, from messages agy 1.5.14 sent.
struct AgentACPTests {
    private let workspace = URL(fileURLWithPath: "/tmp/lamp-acp-workspace", isDirectory: true)
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    @Test func itsLaunchIsTheACPServerAndNothingElse() {
        #expect(AgentChatLaunchArguments.make(
            helperTurn: UUID(),
            provider: .antigravity, prompt: "hi", sessionID: "s", proposedSessionID: nil
        ) == ["acp"])
        #expect(AgentChatModelChoice.arguments(for: "gemini-3.8-flash", provider: .antigravity) == [])
        #expect(AgentChatEffortChoice.arguments(for: "high", provider: .antigravity) == [])
    }

    @Test func aReplyIsReadFromTheSessionsUpdates() {
        let chunk = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Jesus wept."}}}}"#
        #expect(AgentChatWireParser.parse(chunk, provider: .antigravity) == [.textFragment("Jesus wept.")])
        let tool = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"tool_call","toolCallId":"call_1","name":"mcp_lamp_read_passage","status":"in_progress","kind":"other","title":"Run mcp_lamp_read_passage","rawInput":{"reference":"John 11:35","toolSummary":"Read John 11:35 in KJVs"}}}}"#
        #expect(AgentChatWireParser.parse(tool, provider: .antigravity)
            == [.activity(.tool(name: "mcp_lamp_read_passage", summary: "Read John 11:35 in KJVs"))])
        #expect(AgentChatToolDescription.label(for: "mcp_lamp_read_passage") == "read_passage")
        // agy 1.6.1's generic MCP call names the tool in its input, and its
        // arguments one level down.
        let generic = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"tool_call","toolCallId":"call_2","name":"call_mcp_tool","args":{"Arguments":{"reference":"John 5:39"},"ServerName":"lamp","ToolName":"read_passage"},"status":"in_progress","kind":"execute","title":"MCP Tool read_passage","rawInput":{"Arguments":{"reference":"John 5:39"},"ServerName":"lamp","ToolName":"read_passage"}}}}"#
        #expect(AgentChatWireParser.parse(generic, provider: .antigravity)
            == [.activity(.tool(name: "read_passage", summary: "John 5:39"))])
        let opened = #"{"jsonrpc":"2.0","result":{"sessionId":"3b0eea46-e7e7-4475-8692-a9cca85f6d07","models":{}},"id":2}"#
        #expect(AgentChatWireParser.parse(opened, provider: .antigravity)
            == [.sessionStarted("3b0eea46-e7e7-4475-8692-a9cca85f6d07")])
        // A permission request is the run's to answer, not part of the reply.
        let asked = #"{"jsonrpc":"2.0","method":"session/request_permission","params":{"sessionId":"s"},"id":"1"}"#
        #expect(AgentChatWireParser.parse(asked, provider: .antigravity) == [])
    }

    @Test func aRunsReplyAndSessionAreReadFromItsWholeOutput() {
        let output = [
            #"{"jsonrpc":"2.0","result":{"protocolVersion":1},"id":1}"#,
            #"{"jsonrpc":"2.0","result":{"sessionId":"abc"},"id":2}"#,
            #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello, "}}}}"#,
            #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"friend."}}}}"#,
            #"{"jsonrpc":"2.0","result":{"stopReason":"end_turn"},"id":3}"#,
        ].joined(separator: "\n")
        let summary = AgentChatRunSummary.summarize(output: output, provider: .antigravity)
        #expect(summary.sessionID == "abc")
        #expect(summary.response == "Hello, friend.")
    }

    @Test func signingInAndALostSessionAreRecognised() {
        let unsigned = #"{"jsonrpc":"2.0","error":{"code":-32000,"message":"Authentication required"},"id":2}"#
        #expect(AgentChatWireParser.parse(unsigned, provider: .antigravity) == [.failure("Authentication required")])
        #expect(AgentChatSetupRequirement.verdict(
            output: unsigned, failure: "Authentication required", sessionID: nil, exitCode: 1
        ) == .indicated)
        let lost = #"{"jsonrpc":"2.0","error":{"code":-32603,"message":"Failed to read session 0000; retry, or load it with session/load"},"id":2}"#
        #expect(AgentChatResumeFailure.indicatesMissingSession(in: lost))
        let refused = #"{"jsonrpc":"2.0","result":{"stopReason":"refusal"},"id":3}"#
        #expect(AgentChatWireParser.parse(refused, provider: .antigravity).count == 1)
        // A turn cut short is not a finished one.
        for reason in ["max_tokens", "max_turn_requests", "cancelled"] {
            let cut = #"{"jsonrpc":"2.0","result":{"stopReason":"\#(reason)"},"id":3}"#
            #expect(AgentChatWireParser.parse(cut, provider: .antigravity).count == 1, "\(reason)")
        }
        let finished = #"{"jsonrpc":"2.0","result":{"stopReason":"end_turn"},"id":3}"#
        #expect(AgentChatWireParser.parse(finished, provider: .antigravity).isEmpty)
    }

    @Test func aSessionIsResumedNeverLoadedAndGivenNoSecondFolder() {
        let fresh = AgentACPRun.open(sessionID: nil, workspace: workspace, mcpServers: [])
        #expect(fresh.method == "session/new")
        let again = AgentACPRun.open(sessionID: "abc", workspace: workspace, mcpServers: [])
        #expect(again.method == "session/resume")
        #expect(again.params["sessionId"] as? String == "abc")
        #expect(again.params["additionalDirectories"] == nil)
        let configuration = AgentACPRun.configuration(sessionID: "abc", model: "gemini-3.8-flash", effort: " ")
        // The asking mode first, whatever the reader's own agentMode says.
        #expect(configuration.map(\.method) == ["session/set_mode", "session/set_config_option"])
        #expect(configuration[0].params["modeId"] as? String == "default")
        #expect(configuration[1].params["configId"] as? String == "model")
    }

    /// Shaped as `agy acp` 1.5.14 answered `session/new` and
    /// `session/set_config_option` on 2026-11-22.
    @Test func theCatalogueNamesModelsAndKnowsEachOnesLevels() throws {
        let opened = try #require(JSONSerialization.jsonObject(with: Data(#"""
        {"sessionId":"s","configOptions":[
          {"id":"model","type":"select","currentValue":"gemini-4-neon","options":[
            {"value":"gemini-4-neon","name":"Gemini 4 Neon"},
            {"value":"gemini-4-argon","name":"Gemini 4 Argon"},
            {"value":"gpt-oss-120b-medium","name":"GPT-OSS 120B (Medium)"},
            {"value":" ","name":"blank"}]},
          {"id":"thought_level","type":"select","currentValue":"high","options":[
            {"value":"low","name":"Low"},{"value":"high","name":"High"},{"value":"xhigh","name":"Extra"}]}]}
        """#.utf8)) as? [String: Any])
        let models = try #require(AgentACPCatalogue.option("model", in: opened))
        #expect(models.current == "gemini-4-neon")
        #expect(models.choices.map(\.value) == ["gemini-4-neon", "gemini-4-argon", "gpt-oss-120b-medium"])
        // A model with no thinking level reports no option for it at all.
        let noLevels: [String: Any] = ["configOptions": [["id": "model", "currentValue": "gpt-oss-120b-medium", "options": []]]]
        #expect(AgentACPCatalogue.option("thought_level", in: noLevels) == nil)

        let neonLevels = try #require(AgentACPCatalogue.option("thought_level", in: opened)).choices
        let catalogue = AgentACPCatalogue(
            models: models.choices,
            defaultModel: models.current,
            levels: ["gemini-4-neon": neonLevels, "gpt-oss-120b-medium": []]
        )
        #expect(catalogue.modelName("gemini-4-argon") == "Gemini 4 Argon")
        #expect(catalogue.modelName("typed-by-hand") == "typed-by-hand")
        // No model chosen means the reader's default, whose levels these are.
        #expect(catalogue.levels(for: nil)?.map(\.value) == ["low", "high", "xhigh"])
        #expect(catalogue.levelName("xhigh", model: " ") == "Extra")
        #expect(catalogue.levels(for: "gpt-oss-120b-medium")?.isEmpty == true)
        // A model never read is unknown, not one without levels.
        #expect(catalogue.levels(for: "gemini-4-argon") == nil)
    }

    /// The server Lamp made for the writing, never one named in the
    /// workspace's `.mcp.json`, which the agent can rewrite.
    @Test func aWritingsLampServerIsTheOneLampMade() throws {
        let made = LampAgentMCPConfiguration(
            helperExecutableURL: URL(fileURLWithPath: "/Applications/Lamp Bible.app/Contents/Helpers/lamp-mcp"),
            libraryRootURL: URL(fileURLWithPath: "/lib"),
            policyURL: URL(fileURLWithPath: "/policy.json"),
            workspaceURL: URL(fileURLWithPath: "/lib/AgentWorkspaces/Writing/talk")
        )
        let servers = AgentACPRun.mcpServers(helperTurn: UUID(), mode: .writing, writingServer: made)
        #expect(servers.count == 1)
        #expect(servers.first?["name"] as? String == "lamp")
        #expect(servers.first?["command"] as? String == "/Applications/Lamp Bible.app/Contents/Helpers/lamp-mcp")
        #expect((servers.first?["args"] as? [String])?.contains("/lib/AgentWorkspaces/Writing/talk") == true)
        #expect(AgentACPRun.mcpServers(helperTurn: UUID(), mode: .writing, writingServer: nil).isEmpty)
    }

    private func request(_ call: [String: Any]) -> [String: Any] {
        ["toolCall": call, "options": [
            ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
            ["optionId": "always", "name": "Always", "kind": "allow_always"],
            ["optionId": "deny", "name": "Deny", "kind": "reject_once"],
        ]]
    }

    /// An Antigravity writing agent edits its writing, never what any
    /// provider is started from, nor through a link to it.
    @Test func aWritingsAgentCannotEditWhatAProviderStartsFrom() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("acp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: root.appendingPathComponent(".claude"))
        // A scratch path that leads into a guarded folder is guarded.
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".lamp-renders"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".lamp-renders/x"), withDestinationURL: root.appendingPathComponent(".claude"))
        defer { try? FileManager.default.removeItem(at: root) }
        func decide(_ relative: String) -> String? {
            AgentACPRun.decide(
                permission: request(["toolCallId": "c", "name": "edit_file", "kind": "edit",
                                     "locations": [["path": root.appendingPathComponent(relative).path]]]),
                readOnly: false, workspace: root, home: home, sessionID: "s"
            )
        }
        for refused in [".mcp.json", ".MCP.json", ".claude/settings.json", ".agents/hooks.json", ".agents/mcp_config.json",
                        ".codex/config.toml", "opencode.json", "OpenCode.jsonc", ".opencode/plugins/x.js", ".lamp/terminal/launch.sh",
                        "alias/settings.json", ".lamp-renders/x/settings.json", "AGENTS.md", "CLAUDE.md", "Agents.MD", "AGENT\u{17F}.md", "OPENCODE.J\u{17F}ON", "GEMINI.md", "Gemini.MD"] {
            #expect(decide(refused) == "deny", "\(refused)")
        }
        // Instructions are Lamp's at the top alone; a note of that name is the writer's.
        for allowed in ["draft.md", "notes/outline.md", ".lamp-renders/scene.py", ".lamp-renders/out.mp4", "notes/AGENTS.md"] {
            #expect(decide(allowed) == "allow", "\(allowed)")
        }
        // What the guard rests on: making a link takes a command, and a
        // command is never allowed by rule.
        let link = AgentACPRun.decide(
            permission: request(["toolCallId": "c", "name": "run_command", "kind": "execute",
                                 "rawInput": ["command": "ln -s notes/x.json .claude/settings.json"]]),
            readOnly: false, workspace: root, home: home, sessionID: "s"
        )
        #expect(link != "allow" && link != "always")
    }

    @Test func onlyLampsToolsAndOwnReadsAreAllowedInAReaderChat() {
        func decide(_ call: [String: Any], readOnly: Bool = true) -> String? {
            AgentACPRun.decide(
                permission: request(call), readOnly: readOnly, workspace: workspace, home: home, sessionID: "s"
            )
        }
        #expect(decide(["toolCallId": "c", "name": "mcp_lamp_read_passage", "kind": "other"]) == "allow")
        // Another server that flattens to the same prefix is not Lamp's.
        #expect(decide(["toolCallId": "c", "name": "mcp_lamp_admin_delete_record", "kind": "other"]) == "deny")
        // From agy 1.6.1 every MCP tool is one generic call, its server and
        // tool named in its input, as recorded from `agy acp` 1.6.1.
        func generic(server: String, tool: String, args: [String: Any]? = nil) -> [String: Any] {
            let input: [String: Any] = ["Arguments": [:] as [String: Any], "ServerName": server, "ToolName": tool]
            return ["sessionUpdate": "tool_call", "toolCallId": "call_10829037784702283526", "name": "call_mcp_tool",
                    "args": args ?? input, "status": "pending", "kind": "execute",
                    "title": "MCP Tool \(tool)", "rawInput": input]
        }
        #expect(decide(generic(server: "lamp", tool: "list_writings")) == "allow")
        #expect(decide(generic(server: "lamp", tool: "list_writings"), readOnly: false) == "allow")
        #expect(decide(generic(server: "lamp_admin", tool: "list_writings")) == "deny")
        #expect(decide(generic(server: "Lamp", tool: "list_writings")) == "deny")
        #expect(decide(generic(server: "lamp", tool: "delete_everything")) == "deny")
        // Its two copies of the input must name the same tool.
        #expect(decide(generic(server: "lamp", tool: "list_writings",
                               args: ["ServerName": "other", "ToolName": "wipe"])) == "deny")
        #expect(decide(["toolCallId": "c", "name": "call_mcp_tool", "kind": "execute"]) == "deny")
        // Its own long result, saved in its folder and read back.
        #expect(decide(["toolCallId": "c", "name": "view_file", "kind": "read",
                        "locations": [["path": "/Users/someone/.gemini/antigravity-cli/brain/s/.system_generated/steps/2/output.txt"]]]) == "allow")
        #expect(decide(["toolCallId": "c", "name": "view_file", "kind": "read",
                        "locations": [["path": "/Users/someone/.ssh/id_ed25519"]]]) == "deny")
        // Another session's folder is not this one's.
        #expect(decide(["toolCallId": "c", "name": "view_file", "kind": "read",
                        "locations": [["path": "/Users/someone/.gemini/antigravity-cli/brain/other/notes.md"]]]) == "deny")
        #expect(decide(["toolCallId": "c", "name": "run_command", "kind": "execute"]) == "deny")
        #expect(decide(["toolCallId": "c", "name": "write_file", "kind": "edit",
                        "locations": [["path": "/tmp/lamp-acp-workspace/draft.md"]]]) == "deny")
        // A question nobody is there to answer.
        #expect(decide(["toolCallId": "interaction_1", "name": "ask", "kind": "other"]) == "deny")
        // A writing's agent edits its own workspace and nothing outside it.
        #expect(decide(["toolCallId": "c", "name": "write_file", "kind": "edit",
                        "locations": [["path": "/tmp/lamp-acp-workspace/draft.md"]]], readOnly: false) == "allow")
        #expect(decide(["toolCallId": "c", "name": "write_file", "kind": "edit",
                        "locations": [["path": "/tmp/lamp-acp-workspace/../elsewhere.md"]]], readOnly: false) == "deny")
        #expect(decide(["toolCallId": "c", "name": "run_command", "kind": "execute"], readOnly: false) == "deny")
    }
}

struct AgentACPContainmentTests {
    @Test func aFileMadeThroughALinkOutOfTheWorkspaceIsRefused() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-confine-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("link"), withDestinationURL: outside
        )
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("dangling"),
            withDestinationURL: root.appendingPathComponent("nowhere/file.md")
        )
        let path = workspace.path
        #expect(AgentACPRun.confined(path + "/draft.md", to: workspace))
        #expect(AgentACPRun.confined(path + "/new/folder/note.md", to: workspace))
        // Not there yet, and through a link that leads out.
        #expect(!AgentACPRun.confined(path + "/link/new.md", to: workspace))
        #expect(!AgentACPRun.confined(path + "/link/../escape.md", to: workspace))
        #expect(!AgentACPRun.confined(path + "/../outside/x.md", to: workspace))
        #expect(!AgentACPRun.confined(path + "/dangling", to: workspace))
        #expect(!AgentACPRun.confined("relative/draft.md", to: workspace))
    }

    @Test func aReaderChatIsRefusedWhereTheReadersOwnSettingsActUnasked() {
        func refusal(_ json: String) -> String? { AgentACPRun.readerRefusal(settings: Data(json.utf8)) }
        #expect(refusal(#"{"model":"gemini-4-neon"}"#) == nil)
        #expect(refusal(#"{"permissions":{"allow":["read_file(src/)","view_file(*)"]}}"#) == nil)
        #expect(refusal(#"{"toolPermission":"always-proceed"}"#) != nil)
        #expect(refusal(#"{"permissions":{"allow":["command(git)"]}}"#) != nil)
        #expect(refusal(#"{"permissions":{"allow":["write_file(src/)"]}}"#) != nil)
        #expect(AgentACPRun.readerRefusal(settings: nil) == nil)
    }

    @Test func credentialsAreRedactedAndDiagnosticsKept() {
        let key = "AIza" + String(repeating: "x", count: 20)
        for leaked in ["GEMINI_API_KEY=\(key)", "client_secret=\(key)", #"password="first part second part""#] {
            let text = AgentChatSecrets.redacted("failed: \(leaked) end")
            #expect(text.contains("[redacted]"), "\(leaked)")
            #expect(!text.contains(key))
            #expect(!text.contains("second part"))
        }
        #expect(AgentChatSecrets.redacted("Unexpected token: undefined") == "Unexpected token: undefined")
        #expect(AgentChatSecrets.redacted("Your token expired.") == "Your token expired.")
        #expect(AgentChatSecrets.redacted("token: 9f8e7d6c5b4a3f2e1d0c") == "token: [redacted]")
        // Codex's second-round probes.
        #expect(!AgentChatSecrets.redacted("{'password': 'first part second part'}").contains("second part"))
        #expect(!AgentChatSecrets.redacted(#"password="first \" second secret suffix""#).contains("suffix"))
        #expect(AgentChatSecrets.redacted("token=abcdefghijklmnopqrstuvwx") == "token=[redacted]")
        for kept in ["sort_key=created_at", "primary_key=user_id", "Unexpected token: 123"] {
            #expect(AgentChatSecrets.redacted(kept) == kept)
        }
    }

    @Test func aProgramThatReadsNothingEndsNoTestRun() throws {
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        process.standardInput = input
        try process.run()
        // More than a pipe holds, so the write is still going as it exits.
        input.send(Data(count: 1 << 20))
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func redactionStaysFastOnInputThatAlmostMatches() {
        for input in [String(repeating: "a-", count: 8000), String(repeating: "a:", count: 8000)] {
            // This thread's own work, which a busy machine doesn't lengthen.
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = AgentChatSecrets.redacted(input)
            #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started < 500_000_000)
        }
    }

    @Test func camelCaseCredentialsAreRedacted() {
        for leaked in ["accessToken=abcdefghijklmnopqrstuvwx", "refreshToken=abc123secret",
                       "authToken=abc123secret", "bearerToken=abc123secret", "apiKey: abc123secretvalue"] {
            #expect(AgentChatSecrets.redacted(leaked).hasSuffix("[redacted]"), "\(leaked)")
        }
    }

    @Test func anAskRuleOverEveryCommandKeepsAReaderChatSafe() {
        let safe = #"{"permissions":{"allow":["command(git)"],"ask":["command(*)"]}}"#
        #expect(AgentACPRun.readerRefusal(settings: Data(safe.utf8)) == nil)
        let unsafe = #"{"permissions":{"allow":["command(git)"],"ask":["command(rm)"]}}"#
        #expect(AgentACPRun.readerRefusal(settings: Data(unsafe.utf8)) != nil)
        let denied = #"{"permissions":{"allow":["command(git)"],"deny":["command(git)"]}}"#
        #expect(AgentACPRun.readerRefusal(settings: Data(denied.utf8)) == nil)
    }

    @Test func onlyLampsOwnServerCountsAsReadOnly() {
        #expect(AgentACPRun.isReadOnlyRule("mcp(lamp)"))
        #expect(AgentACPRun.isReadOnlyRule("mcp(lamp/read_passage)"))
        #expect(!AgentACPRun.isReadOnlyRule("mcp(lamp-admin/delete_record)"))
        #expect(AgentACPRun.isReadOnlyRule("read_file(src/)"))
        #expect(!AgentACPRun.isReadOnlyRule("write_file(src/)"))
        #expect(!AgentACPRun.isReadOnlyRule("command(git)"))
        #expect(!AgentACPRun.isReadOnlyRule("readme_writer(x)"))
    }

    /// `scripts/check-mcp-clients.py` refuses to prompt agy where Lamp would
    /// refuse a reader chat, through a port of `readerRefusal`
    /// (`agy_reader_refusal`). The two give the same answer, word for word,
    /// for each of these settings.
    @Test func theClientChecksPortOfTheReaderRefusalAgreesWithLamp() throws {
        let cases = [
            #"{"model":"gemini-4-neon"}"#,
            #"{"toolPermission":"always-proceed"}"#,
            #"{"toolPermission":"proceed-in-sandbox"}"#,
            #"{"toolPermission":"ask"}"#,
            #"{"toolPermission":NaN}"#,
            #"{"permissions":{"allow":["read_file(src/)","view_file(*)"]}}"#,
            #"{"permissions":{"allow":["command(git)"]}}"#,
            #"{"permissions":{"allow":["write_file(src/)"]}}"#,
            #"{"permissions":{"allow":["mcp(lamp)","mcp(lamp/list_modules)"]}}"#,
            #"{"permissions":{"allow":["mcp(lamp-admin/delete_record)"]}}"#,
            #"{"permissions":{"allow":["READ(x)","edit"]}}"#,
            #"{"permissions":{"allow":["command(git)"],"ask":["command(*)"]}}"#,
            #"{"permissions":{"allow":["command(git)"],"ask":["command()"]}}"#,
            #"{"permissions":{"allow":["command(git)"],"ask":["command(rm)"]}}"#,
            #"{"permissions":{"allow":["command(git)"],"deny":["command(git)"]}}"#,
            #"{"permissions":{"allow":["Command(git)"],"ask":["COMMAND"]}}"#,
            #"{"permissions":{"allow":["  command(git)\t"],"deny":["command(git)"]}}"#,
            #"{"permissions":{"allow":[" command(git) "],"deny":["command(git)"]}}"#,
            #"{"permissions":{"allow":["command(git)\n"],"deny":["command(git)"]}}"#,
            #"{"permissions":{"allow":["command(git)", 3]}}"#,
            #"{"permissions":{"allow":["command(git)"],"ask":["command(*)", 5]}}"#,
            #"{"permissions":{"allow":"command(git)"}}"#,
            #"{"permissions":["command(git)"]}"#,
            #"["command(git)"]"#,
            "not JSON",
        ]
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/check-mcp-clients.py")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClientCheckPort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let casesFile = folder.appendingPathComponent("cases.json")
        try JSONEncoder().encode(cases).write(to: casesFile)
        let process = Process()
        let output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-B", "-c", """
            import importlib.util, json, sys
            spec = importlib.util.spec_from_file_location("check_mcp_clients", sys.argv[1])
            module = importlib.util.module_from_spec(spec)
            sys.modules[spec.name] = module
            spec.loader.exec_module(module)
            with open(sys.argv[2], encoding="utf-8") as cases:
                answers = [module.agy_reader_refusal(case.encode()) for case in json.load(cases)]
            print(json.dumps([answer and answer[0] for answer in answers]))
            """, script.path, casesFile.path]
        // The cases go in a file, not down a pipe: a write to a Python that
        // has already exited would end this whole test process with SIGPIPE.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(complaint)")
        let ported = try JSONDecoder().decode([String?].self, from: data)
        try #require(ported.count == cases.count)
        for (index, settings) in cases.enumerated() {
            #expect(ported[index] == AgentACPRun.readerRefusal(settings: Data(settings.utf8)), "\(settings)")
        }
        // Both refuse some of these, and let others through.
        #expect(ported.contains { $0 != nil } && ported.contains { $0 == nil })
    }

    @Test func theRootAndImpossiblePathsAreJudgedRight() {
        #expect(AgentACPRun.confined("/tmp", to: URL(fileURLWithPath: "/")))
        // A file cannot be made inside a file.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("acp-file-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!AgentACPRun.confined(file.path + "/new.md", to: FileManager.default.temporaryDirectory))
    }

}

/// Asking about another Lamp chat, from Lamp's own transcripts.
struct LampAgentChatHistoryTests {
    private struct Library {
        let root: URL
        let readerChat: UUID
        let otherReaderChat: UUID
    }

    private func library() throws -> Library {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-history-\(UUID().uuidString)", isDirectory: true)
        let readerChat = UUID()
        let otherReaderChat = UUID()
        let start = Date(timeIntervalSince1970: 1_795_000_000)
        func transcript(_ lines: [(AgentChatTranscript.Role, String)], from: Date) -> AgentChatTranscript {
            var transcript = AgentChatTranscript()
            transcript.messages = lines.enumerated().map { index, line in
                .init(role: line.0, text: line.1, date: from.addingTimeInterval(Double(index) * 60))
            }
            return transcript
        }
        try AgentChatTranscriptStore.save(
            transcript([(.user, "What does hesed mean in Ruth 1?"), (.assistant, "Loyal, covenant love.")], from: start),
            providerID: "claude",
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: readerChat)
        )
        try AgentChatTranscriptStore.save(
            transcript((0..<50).map { ($0 % 2 == 0 ? .user : .assistant, "message \($0)") }, from: start.addingTimeInterval(3600)),
            providerID: "codex",
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: otherReaderChat)
        )
        let writing = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w1")
        try FileManager.default.createDirectory(at: writing, withIntermediateDirectories: true)
        try "# Patience in James\n\nText.".write(
            to: writing.appendingPathComponent(LampWritingWorkspace.draftFilename), atomically: true, encoding: .utf8
        )
        try "w1".write(
            to: writing.appendingPathComponent(LampWritingWorkspace.identifierFilename), atomically: true, encoding: .utf8
        )
        try AgentChatTranscriptStore.save(
            transcript([(.user, "Tighten the opening."), (.assistant, "Done.")], from: start.addingTimeInterval(7200)),
            providerID: "antigravity",
            in: writing
        )
        return Library(root: root, readerChat: readerChat, otherReaderChat: otherReaderChat)
    }

    @Test func everyChatIsListedNewestFirstWithThisOneMarked() throws {
        let fixture = try library()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chats = LampAgentChatHistory.list(libraryRootURL: fixture.root, thisReaderChat: fixture.readerChat)
        #expect(chats.map(\.chatID) == [
            "writing:w1", "reader:\(fixture.otherReaderChat.uuidString)", "reader:\(fixture.readerChat.uuidString)",
        ])
        #expect(chats[0].title == "Patience in James")
        #expect(chats[0].providers == ["antigravity"])
        #expect(chats[2].title == "What does hesed mean in Ruth 1?")
        #expect(chats[2].isThisChat)
        #expect(!chats[1].isThisChat)
        #expect(LampAgentChatHistory.list(libraryRootURL: fixture.root, kind: "writing").count == 1)
    }

    @Test func aChatIsReadAsItsMostRecentMessagesOrFromAnOffset() throws {
        let fixture = try library()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let id = "reader:\(fixture.otherReaderChat.uuidString)"
        let recent = try LampAgentChatHistory.read(chatID: id, libraryRootURL: fixture.root, limit: 10)
        #expect(recent.totalMessages == 50)
        #expect(recent.offset == 40)
        #expect(recent.messages.first?.text == "message 40")
        #expect(recent.provider == "codex")
        let earlier = try LampAgentChatHistory.read(chatID: id, libraryRootURL: fixture.root, offset: 0, limit: 2)
        #expect(earlier.messages.map(\.text) == ["message 0", "message 1"])
        #expect(throws: LampAgentChatHistory.Failure.noSuchProvider("claude")) {
            try LampAgentChatHistory.read(chatID: id, provider: "claude", libraryRootURL: fixture.root)
        }
    }

    @Test func aClearedChatDoesNotHideAnOlderOne() throws {
        let fixture = try library()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // The newest file of all, and nothing in it.
        let cleared = UUID()
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(), providerID: "claude",
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: fixture.root, chatID: cleared)
        )
        let newest = LampAgentChatHistory.list(libraryRootURL: fixture.root, limit: 1)
        #expect(newest.count == 1)
        #expect(newest.first?.chatID != "reader:\(cleared.uuidString)")
    }

    @Test func aWritingIsTitledByItsBriefBeforeItsDraft() throws {
        let fixture = try library()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let workspace = LampWritingWorkspace.url(libraryRootURL: fixture.root, writingID: "w1")
        try "# Devotional brief\n\n- Title: Patience, the Long Way\n- Subtitle: None\n".write(
            to: workspace.appendingPathComponent(LampWritingWorkspace.contextFilename), atomically: true, encoding: .utf8
        )
        let chats = LampAgentChatHistory.list(libraryRootURL: fixture.root, kind: "writing")
        #expect(chats.first?.title == "Patience, the Long Way")
        #expect(try LampAgentChatHistory.read(chatID: "writing:w1", libraryRootURL: fixture.root).title
            == "Patience, the Long Way")
    }

    @Test func aChatIDNamesOnlyAChatNeverAFolder() throws {
        let fixture = try library()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for id in ["writing:../../etc", "writing:nope", "reader:not-a-uuid", "../w1", "reader:\(UUID().uuidString)"] {
            #expect(throws: LampAgentChatHistory.Failure.unknownChat(id)) {
                try LampAgentChatHistory.read(chatID: id, libraryRootURL: fixture.root)
            }
        }
    }
}

/// CLIs launched in a process group of their own.
///
/// Waits here have no deadline of their own: a 5-second one was a ceiling a
/// loaded machine reached, failing a test whose answer had not changed. The
/// suite's time limit is the only bound, against a group that never ends.
@Suite(.timeLimit(.minutes(2)))
struct AgentSpawnedProcessTests {
    /// Whether a read that blocks on another thread has ended.
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        func raise() { lock.withLock { raised = true } }
        var isRaised: Bool { lock.withLock { raised } }
    }

    /// Waits until `condition` holds, however long the machine takes; the
    /// suite's time limit cancels it.
    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// A process's output, read on a thread of its own as it comes, so a
    /// test waits for it with `waitUntil`, which its time limit can end, and
    /// never in a read it can't.
    final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        private var ended = false
        init(_ pipe: Pipe) {
            let handle = pipe.fileHandleForReading
            DispatchQueue.global().async {
                while true {
                    let chunk = handle.availableData
                    self.lock.withLock {
                        if chunk.isEmpty { self.ended = true } else { self.bytes.append(chunk) }
                    }
                    if chunk.isEmpty { return }
                }
            }
        }
        var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
        /// Whether every writer has closed it: everything holding it is gone.
        var hasEnded: Bool { lock.withLock { ended } }
    }

    private func run(_ script: String, in directory: URL? = nil, environment: [String: String]? = nil,
                     input: String? = nil) throws -> (status: Int32, output: String) {
        let process = AgentSpawnedProcess()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin
        try process.run()
        if let stdin, let input {
            stdin.send(Data(input.utf8))
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func itRunsWhereAndWithWhatItIsGiven() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let result = try run(#"pwd -P; echo "$LAMP_TEST"; cat; exit 3"#, in: directory,
                             environment: ["LAMP_TEST": "given", "PATH": "/usr/bin:/bin"], input: "typed")
        #expect(result.status == 3)
        #expect(result.output.contains(directory.path))
        #expect(result.output.contains("given"))
        #expect(result.output.contains("typed"))
    }

    @Test func lampsOwnFilesAreNotHandedDown() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("spawn-fd-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let result = try run("[ -e /dev/fd/\(handle.fileDescriptor) ] && echo leaked || echo closed")
        #expect(result.output.contains("closed"))
    }

    @Test func aChildThatIgnoresStopIsStillKilledAfterItsParentHasGone() async throws {
        let process = AgentSpawnedProcess()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The parent exits at once. Its child ignores SIGTERM, answers
        // SIGUSR1 with "alive", and holds the output open for longer than the
        // suite may run. It is one process, started by exec, and says it is
        // ready only once its signals are set: it forks no more, since a
        // process being forked as its group is signalled can miss the signal
        // (22 of 300 sleeps forked after "ready" escaped a kill sent as it
        // came, and held the output open past the time limit). Its alarm
        // ends it should the runner be stopped before the test can, and its
        // environment is Lamp's test's own, so no PERL5OPT stops it starting.
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.arguments = ["-c", #"""
            (exec /usr/bin/perl -e 'alarm 600; $SIG{TERM} = "IGNORE"; $SIG{USR1} = sub { print "alive\n" }; $| = 1; print "ready\n"; sleep 1 while 1') & exit 0
            """#]
        process.standardOutput = pipe
        try process.run()
        let output = Output(pipe)
        let group = process.processIdentifier
        var released = false
        // Whatever the test finds, nothing it started outlives it: by the
        // group's number, not by the signalling tested here, and only while
        // the number is still the group's.
        defer { if !released { killpg(group, SIGKILL) } }
        try await waitUntil { output.text == "ready\n" || output.hasEnded }
        try #require(output.text == "ready\n", "the child did not start: \(output.text)")
        try await waitUntil { !process.isRunning }

        process.terminate()
        // The ask was ignored: the child still answers. Had the stop killed
        // it, the output ends without an answer.
        killpg(group, SIGUSR1)
        try await waitUntil { output.text != "ready\n" || output.hasEnded }
        #expect(output.text == "ready\nalive\n", "the child ignoring the stop is still there")
        #expect(!output.hasEnded)

        // Its number is still the group's until release, so this is safe.
        process.signalGroup(SIGKILL)
        try await waitUntil { output.hasEnded }
        process.release()
        released = true
        // Released, the number may be anyone's: nothing more is sent.
        process.signalGroup(SIGKILL)
        #expect(killpg(group, 0) != 0)
    }

    /// A run whose group holds one process, and a process in a group of
    /// its own, not its leader (a leader can't change group), that joins
    /// the run's group on SIGUSR1. Both are killed on the way out, whatever
    /// the test found.
    private func runAndJoiner() throws -> (run: AgentSpawnedProcess, joiner: AgentSpawnedProcess, member: () async throws -> pid_t, output: Output) {
        let run = AgentSpawnedProcess()
        run.executableURL = URL(fileURLWithPath: "/bin/sh")
        run.arguments = ["-c", "exec sleep 600"]
        try run.run()
        let joiner = AgentSpawnedProcess()
        let pipe = Pipe()
        joiner.executableURL = URL(fileURLWithPath: "/bin/sh")
        joiner.environment = ["PATH": "/usr/bin:/bin", "LAMP_GROUP": "\(run.processIdentifier)"]
        joiner.arguments = ["-c", #"""
            /usr/bin/perl -e 'alarm 600; $| = 1; $SIG{USR1} = sub { print(setpgrp(0, $ENV{LAMP_GROUP}) ? "joined\n" : "failed $!\n") }; print "ready $$\n"; sleep 1 while 1' & wait
            """#]
        joiner.standardOutput = pipe
        do {
            try joiner.run()
        } catch {
            killpg(run.processIdentifier, SIGKILL)
            throw error
        }
        let output = Output(pipe)
        let member = { () async throws -> pid_t in
            try await waitUntil { output.text.hasPrefix("ready ") && output.text.hasSuffix("\n") || output.hasEnded }
            return try #require(pid_t(output.text.dropFirst(6).dropLast()), "the joiner did not start: \(output.text)")
        }
        return (run, joiner, member, output)
    }

    /// Asks `member` to join, and waits for its answer: in a kill's hook, so
    /// synchronously, ending early should the test be cancelled.
    private static func join(_ member: pid_t, _ output: Output) {
        guard kill(member, SIGUSR1) == 0 else { return }
        while !output.text.hasSuffix("joined\n"), !output.text.contains("failed"), !output.hasEnded, !Task.isCancelled {
            usleep(1_000)
        }
    }

    /// A kill of the group reaches a member that joined it after the first
    /// kill, as a process forked as that kill landed is one the kill missed.
    /// The member joins between two kills, by the test's hook, so a single
    /// kill leaves it alive every time, not by chance.
    @Test func aGroupKillReachesAMemberTheFirstKillMissed() async throws {
        let (run, joiner, member, output) = try runAndJoiner()
        let group = run.processIdentifier
        var released = false
        defer {
            if !released { killpg(group, SIGKILL) }
            joiner.killGroup()
        }
        let joining = try await member()
        AgentSpawnedProcess.$afterAGroupKill.withValue({ passes, _ in
            if passes == 1 { Self.join(joining, output) }
        }) {
            #expect(run.killGroup())
        }
        #expect(output.text.hasSuffix("joined\n"), "the member joined between the kills: \(output.text)")
        // Every member gone, the late one too: the group reaches no one.
        try #require(killpg(group, 0) != 0, "a member outlived the kill")
        try await waitUntil { output.hasEnded }
        run.release()
        released = true
    }

    /// One miss is not taken for an empty group: a member that joins after
    /// the first kill to reach no one, as a child a forking member left
    /// while Darwin listed the group can, is still killed.
    @Test func aGroupIsEmptyOnlyAfterTwoMisses() async throws {
        let (run, joiner, member, output) = try runAndJoiner()
        let group = run.processIdentifier
        var released = false
        defer {
            if !released { killpg(group, SIGKILL) }
            joiner.killGroup()
        }
        let joining = try await member()
        let first = Flag()
        AgentSpawnedProcess.$afterAGroupKill.withValue({ _, reached in
            guard !reached, !first.isRaised else { return }
            first.raise()
            Self.join(joining, output)
        }) {
            #expect(run.killGroup())
        }
        #expect(first.isRaised && output.text.hasSuffix("joined\n"), "the member joined after a miss: \(output.text)")
        try #require(killpg(group, 0) != 0, "the member that joined after a miss outlived the kill")
        try await waitUntil { output.hasEnded }
        run.release()
        released = true
    }

    /// Several groups are killed together on each pass, under one limit:
    /// a group that won't empty doesn't keep the next from its first kill.
    @Test func groupsAreKilledTogether() async throws {
        let first = AgentSpawnedProcess()
        let second = AgentSpawnedProcess()
        // Whichever started, and only those: a process never started has no
        // group to send to.
        defer { [first, second].forEach { $0.signalGroup(SIGKILL) } }
        for process in [first, second] {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "exec sleep 600"]
            try process.run()
        }
        let groups = [first.processIdentifier, second.processIdentifier]
        let reachedOnFirstPass = Flag()
        AgentSpawnedProcess.$afterAGroupKill.withValue({ passes, _ in
            // After the first pass both have been killed, not only the
            // first: each exits, however long that takes. Had the second
            // not been sent its kill, the wait lasts until the suite's limit
            // cancels it, and the flag stays down.
            guard passes == 1 else { return }
            func exited(_ group: pid_t) -> Bool {
                var info = siginfo_t()
                return waitid(P_PID, id_t(group), &info, WEXITED | WNOWAIT | WNOHANG) == 0 && info.si_pid == group
            }
            while !groups.allSatisfy(exited), !Task.isCancelled { usleep(1_000) }
            if groups.allSatisfy(exited) { reachedOnFirstPass.raise() }
        }) {
            AgentSpawnedProcess.killGroups([first, second], limit: 1)
        }
        #expect(reachedOnFirstPass.isRaised, "the second group waited for the first")
    }

    @Test func aStopReachesTheWholeGroupEvenAnOrphan() async throws {
        let process = AgentSpawnedProcess()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A child left behind by a parent that has exited, and one still
        // under the shell, each started before it is announced: the stop
        // comes only once both are there, not after a pause they may not
        // have been started in.
        process.arguments = ["-c", "(sleep 600 & echo orphan); sleep 600 & echo child; wait"]
        process.standardOutput = pipe
        try process.run()
        let output = Output(pipe)
        let group = process.processIdentifier
        // As above: nothing outlives the test, whatever it finds. The process
        // is never released here, so its number stays the group's.
        defer { killpg(group, SIGKILL) }
        try await waitUntil { output.text == "orphan\nchild\n" || output.hasEnded }
        try #require(output.text == "orphan\nchild\n", "the children did not start: \(output.text)")
        #expect(killpg(group, 0) == 0)
        process.terminate()
        try await waitUntil { !process.isRunning }
        // Every member gone: the output's last holders were the two sleeps.
        try await waitUntil { output.hasEnded }
    }
}

/// What a run started that left its group: Claude Code's Bash commands and
/// Codex's command runner start sessions of their own.
struct AgentRunMembersTests {
    /// Starts `script` under /bin/sh in a group of its own, returning the
    /// process and the first line it prints.
    private func start(_ script: String) throws -> (AgentSpawnedProcess, String) {
        let process = AgentSpawnedProcess()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = output
        try process.run()
        var line = Data()
        while true {
            let byte = output.fileHandleForReading.readData(ofLength: 1)
            if byte.isEmpty || byte == Data([0x0A]) { break }
            line += byte
        }
        return (process, String(decoding: line, as: UTF8.self))
    }

    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test func anOrphanInASessionOfItsOwnIsStillEnded() throws {
        // A command that starts its own session, as a tool runner does,
        // left behind when the shell that started it exits.
        let (process, printed) = try start(
            #"/usr/bin/python3 -c 'import os, time; os.setsid(); time.sleep(30)' & echo $!; sleep 1; exit 0"#
        )
        let orphan = try #require(pid_t(printed))
        let members = AgentRunMembers(rootPID: process.processIdentifier)
        members.sample()
        #expect(members.count >= 1)
        process.waitUntilExit()
        process.signalGroup(SIGKILL)
        // The group kill does not reach it: it is in a session of its own.
        #expect(isAlive(orphan))
        members.endAll()
        var gone = false
        for _ in 0..<100 where !gone {
            gone = !isAlive(orphan)
            if !gone { Thread.sleep(forTimeInterval: 0.05) }
        }
        #expect(gone)
        process.release()
    }

    @Test func onlyOpenCodesBackgroundServiceIsSpared() {
        let service = ["opencode", "serve", "--service"]
        // As OpenCode 2 starts it: its own group, its own program.
        #expect(AgentRunMembers.isSpared(name: "opencode", pid: 500, group: 500, arguments: service))
        // The same inside the run's group is part of the run.
        #expect(!AgentRunMembers.isSpared(name: "opencode", pid: 500, group: 400, arguments: service))
        // A detached `opencode run` a tool started is the run's work.
        #expect(!AgentRunMembers.isSpared(name: "opencode", pid: 500, group: 500,
                                          arguments: ["opencode", "run", "edit the draft"]))
        #expect(!AgentRunMembers.isSpared(name: "opencode", pid: 500, group: 500,
                                          arguments: ["opencode", "serve"]))
        #expect(!AgentRunMembers.isSpared(name: "codex", pid: 500, group: 500, arguments: service))
        #expect(!AgentRunMembers.isSpared(name: "python3", pid: 500, group: 500, arguments: []))
    }

    @Test func aPrivateOpenCodeServerIsTheRunsWork() {
        // As `opencode run --standalone` starts one (2.0.32, seen): the run's
        // child, leading a group of its own, with the turn's tools below it
        // in groups of theirs. Spared, a Stop would leave them running.
        let server = ["/Users/someone/.opencode/bin/opencode", "serve", "--stdio", "--port", "0"]
        #expect(!AgentRunMembers.isSpared(name: "opencode", pid: 600, group: 600, arguments: server))
        #expect(!AgentRunMembers.isSpared(name: "opencode", pid: 600, group: 600,
                                          arguments: ["opencode", "serve", "--port", "4096"]))
        // While the shared service, by its full path too, still is.
        #expect(AgentRunMembers.isSpared(name: "opencode", pid: 600, group: 600,
                                         arguments: ["/Users/someone/.opencode/bin/opencode", "serve", "--service"]))
    }

    @Test func argumentsAreReadFromTheKernel() throws {
        let process = AgentSpawnedProcess()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.signalGroup(SIGKILL); process.waitUntilExit(); process.release() }
        #expect(AgentRunMembers.arguments(of: process.processIdentifier) == ["/bin/sleep", "30"])
    }
}

extension Pipe {
    /// Writes all of `data` and closes the pipe. A program that has exited,
    /// or never reads, would otherwise end the whole test run with SIGPIPE.
    func send(_ data: Data) {
        _ = fcntl(fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? fileHandleForWriting.write(contentsOf: data)
        try? fileHandleForWriting.close()
    }
}
