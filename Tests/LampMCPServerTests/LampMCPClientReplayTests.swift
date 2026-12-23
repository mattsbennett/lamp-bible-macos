import Foundation
import LampBibleMacSupport
import LampCore
import Logging
import MCP
@testable import LampMCPServer
import System
import Testing

/// Each client Lamp is used from, replayed against the helper's server as it
/// opens: today with MCP 2026-07-28's `server/discover`, each request then
/// standing alone, and an older Codex, or any client falling back, with
/// `initialize`.
/// Replies are awaited by id on the transport's own stream, so a request the
/// server leaves unanswered fails the suite's time limit rather than hanging.
@Suite(.timeLimit(.minutes(1)))
struct LampMCPClientReplayTests {
    /// How a client opens, and what it sends after.
    struct Replay: Sendable, CustomTestStringConvertible {
        let client: String
        /// The client's first line, verbatim, as `scripts/check-mcp-clients.py`
        /// recorded it.
        let opening: String
        /// Its lines after that, through its call of `list_modules`, verbatim
        /// from the `fixture.jsonl` that `check-mcp-clients.py --call --keep`
        /// writes.
        var later: [String] = []
        /// Whether its lines call `list_modules`.
        var callsListModules = true
        var testDescription: String { client }
    }

    /// Clients on 2026-07-28, every line verbatim as `scripts/check-mcp-clients.py
    /// --call --keep` recorded it against this helper (2026-12-22), from
    /// `server/discover` through the call of `list_modules`.
    static let statelessClients = [
        Replay(
            client: "agy 1.6.1",
            opening: #"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{"listChanged":true}},"io.modelcontextprotocol/clientInfo":{"name":"antigravity-client","version":"v1.0.0"},"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#,
            later: [
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{"listChanged":true}},"io.modelcontextprotocol/clientInfo":{"name":"antigravity-client","version":"v1.0.0"},"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/roots/list_changed","params":{}}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"antigravity.google/artifacts_dir":"/Users/matthewbennett/.gemini/antigravity-cli/brain/022f9794-d4fd-4354-bb5d-95536ac23770","antigravity.google/conversation_id":"022f9794-d4fd-4354-bb5d-95536ac23770","antigravity.google/root_conversation_id":"022f9794-d4fd-4354-bb5d-95536ac23770","io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{"listChanged":true}},"io.modelcontextprotocol/clientInfo":{"name":"antigravity-client","version":"v1.0.0"},"io.modelcontextprotocol/protocolVersion":"2026-07-28","progressToken":"709e3f43-f2a2-4c39-946c-6445fdb9f35b:2"},"name":"list_modules","arguments":{}}}"#,
            ]
        ),
        Replay(
            client: "Claude Code 2.1.354",
            opening: #"{"jsonrpc":"2.0","id":"server-discover-probe-1","method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.354","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code"},"io.modelcontextprotocol/clientCapabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}},"extensions":{"io.modelcontextprotocol/tasks":{}}}}}}"#,
            later: [
                #"{"method":"prompts/list","jsonrpc":"2.0","id":0,"params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.354","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code"},"io.modelcontextprotocol/clientCapabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}},"extensions":{"io.modelcontextprotocol/tasks":{}}}}}}"#,
                #"{"method":"tools/list","jsonrpc":"2.0","id":1,"params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.354","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code"},"io.modelcontextprotocol/clientCapabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}},"extensions":{"io.modelcontextprotocol/tasks":{}}}}}}"#,
                #"{"method":"tools/call","params":{"name":"list_modules","arguments":{},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.354","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code"},"io.modelcontextprotocol/clientCapabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}}},"claudecode/toolUseId":"toolu_01TYE3tt3VcGhMEQqj3Vqay5","progressToken":2}},"jsonrpc":"2.0","id":2}"#,
            ]
        ),
        Replay(
            client: "Codex 0.177.1",
            opening: #"{"jsonrpc":"2.0","id":0,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.177.1"},"io.modelcontextprotocol/clientCapabilities":{"experimental":{"codex/auth-change":{}},"extensions":{"codex/connection-lease":{}},"elicitation":{"form":{},"url":{}}}}}}"#,
            later: [
                #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.177.1"},"io.modelcontextprotocol/clientCapabilities":{"experimental":{"codex/auth-change":{}},"extensions":{"codex/connection-lease":{}},"elicitation":{"form":{},"url":{}}},"progressToken":0}}}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"_meta":{"callId":"exec-044e09b8-a00d-445a-87c8-4980e19c0b83","x-codex-turn-metadata":{"session_id":"01a29fcd-cdaa-7d81-b0d1-700bdb8df53b","thread_id":"01a29fcd-cdaa-7d81-b0d1-700bdb8df53b","reasoning_effort":"medium","turn_id":"01a29fcd-d0eb-7cd3-b8e6-07c7403e5664","model":"gpt-6.2-sol","thread_source":"user","turn_trigger":"exec","sandbox":"seatbelt","sandbox_mode":"read-only","auto_review_enabled":false,"node_repl_auto_review_required":true,"node_repl_disabled":false,"turn_started_at_unix_ms":1797977395450,"codex_version":"0.177.1"},"threadId":"01a29fcd-cdaa-7d81-b0d1-700bdb8df53b","sessionId":"01a29fcd-cdaa-7d81-b0d1-700bdb8df53b","windowId":"01a29fcd-cdaa-7d81-b0d1-700bdb8df53b:0","itemId":"ctc_07569be3cd02f57b016b2af537ec1887d287722d2c10b3f3bb","io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.177.1"},"io.modelcontextprotocol/clientCapabilities":{"experimental":{"codex/auth-change":{}},"extensions":{"codex/connection-lease":{}},"elicitation":{"form":{},"url":{}}},"progressToken":1},"arguments":{},"name":"list_modules"}}"#,
            ]
        ),
        // Its lines stop at its listing: its model, out of free usage, never
        // called a tool, so this replay makes no call either.
        Replay(
            client: "OpenCode 2.5.1",
            opening: #"{"jsonrpc":"2.0","id":"server-discover-probe-1","method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"opencode","version":"2.5.1"},"io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{},"extensions":{"io.modelcontextprotocol/events":{}}}}}}"#,
            later: [
                #"{"method":"tools/list","jsonrpc":"2.0","id":0,"params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"opencode","version":"2.5.1"},"io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{},"extensions":{"io.modelcontextprotocol/events":{}}}}}}"#,
                #"{"method":"prompts/list","jsonrpc":"2.0","id":1,"params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"opencode","version":"2.5.1"},"io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{},"url":{}},"roots":{},"extensions":{"io.modelcontextprotocol/events":{}}}}}}"#,
            ],
            callsListModules: false
        ),
    ]

    /// Clients that `initialize`: an older Codex, and each current client
    /// falling back to it. Every line is verbatim; where `later` is empty the
    /// test sends its own `tools/list` and call.
    static let handshakeClients = [
        // Codex 0.156.1, which opened with `initialize`, its `experimental`
        // capability an object, as the specification has it.
        Replay(
            client: "Codex 0.156.1",
            opening: #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"experimental":{"codex/auth-change":{}},"elicitation":{"form":{},"url":{}}},"clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.156.1"}}}"#
        ),
        // agy 1.6.1, verbatim against the helper on swift-sdk 0.12.1,
        // which answered its `server/discover` -32601 (2026-12-22).
        Replay(
            client: "agy 1.6.1, falling back",
            opening: #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"clientInfo":{"name":"antigravity-client","version":"v1.0.0"},"protocolVersion":"2025-11-25","capabilities":{"elicitation":{"form":{},"url":{}},"roots":{"listChanged":true}}}}"#,
            later: [
                #"{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/roots/list_changed","params":{}}"#,
                #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"_meta":{"antigravity.google/artifacts_dir":"/Users/matthewbennett/.gemini/antigravity-cli/brain/b0ebcdad-c285-4677-9206-82203522c20e","antigravity.google/conversation_id":"b0ebcdad-c285-4677-9206-82203522c20e","antigravity.google/root_conversation_id":"b0ebcdad-c285-4677-9206-82203522c20e","progressToken":"387d033c-047d-475d-b0ff-967558a5feba:2"},"name":"list_modules","arguments":{}}}"#,
            ]
        ),
        // Claude Code 2.1.354, verbatim against the helper on swift-sdk 0.12.1,
        // which answered its `server/discover` -32601 (2026-12-22).
        Replay(
            client: "Claude Code 2.1.354, falling back",
            opening: #"{"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{"roots":{"listChanged":true},"elicitation":{"form":{},"url":{}}},"clientInfo":{"name":"claude-code","title":"Claude Code","version":"2.1.354","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code"}},"jsonrpc":"2.0","id":0}"#,
            later: [
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"method":"tools/list","jsonrpc":"2.0","id":1}"#,
                #"{"method":"prompts/list","jsonrpc":"2.0","id":2}"#,
                #"{"method":"tools/call","params":{"name":"list_modules","arguments":{},"_meta":{"claudecode/toolUseId":"toolu_01WTzFn9dwMKL968YzHjipGA","progressToken":3}},"jsonrpc":"2.0","id":3}"#,
            ]
        ),
        // Codex 0.177.1, verbatim against the helper on swift-sdk 0.12.1,
        // which answered its `server/discover` -32601 (2026-12-22).
        Replay(
            client: "Codex 0.177.1, falling back",
            opening: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"experimental":{"codex/auth-change":{}},"extensions":{"codex/connection-lease":{}},"elicitation":{"form":{},"url":{}}},"clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.177.1"}}}"#,
            later: [
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"progressToken":0}}}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"callId":"exec-a82be84d-8d26-4312-8661-58930baafe9c","x-codex-turn-metadata":{"session_id":"01a29fcb-fcf4-7ad0-91a2-711d78bb939e","thread_id":"01a29fcb-fcf4-7ad0-91a2-711d78bb939e","reasoning_effort":"medium","turn_id":"01a29fcc-015a-7230-b63d-dc67bc424262","model":"gpt-6.2-sol","thread_source":"user","turn_trigger":"exec","sandbox":"seatbelt","sandbox_mode":"read-only","auto_review_enabled":false,"node_repl_auto_review_required":true,"node_repl_disabled":false,"turn_started_at_unix_ms":1797977276773,"codex_version":"0.177.1"},"threadId":"01a29fcb-fcf4-7ad0-91a2-711d78bb939e","sessionId":"01a29fcb-fcf4-7ad0-91a2-711d78bb939e","windowId":"01a29fcb-fcf4-7ad0-91a2-711d78bb939e:0","itemId":"ctc_076c21114a077b6c016b2af4c1539487d28cb1f5d55c5753a8","progressToken":1},"name":"list_modules","arguments":{}}}"#,
            ]
        ),
        // OpenCode 2.5.1, verbatim against the helper on swift-sdk 0.12.1,
        // which answered its `server/discover` -32601 (2026-12-22).
        // Its lines stop at its listing: its model, out of free usage, never
        // called a tool, so this replay makes no call either.
        Replay(
            client: "OpenCode 2.5.1, falling back",
            opening: #"{"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{"elicitation":{"form":{},"url":{}},"roots":{},"extensions":{"io.modelcontextprotocol/events":{}}},"clientInfo":{"name":"opencode","version":"2.5.1"}},"jsonrpc":"2.0","id":0}"#,
            later: [
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"method":"tools/list","jsonrpc":"2.0","id":1}"#,
                #"{"method":"prompts/list","jsonrpc":"2.0","id":2}"#,
            ],
            callsListModules: false
        ),
    ]

    @Test(arguments: statelessClients)
    func aclientOnTheNewRevisionIsServedStatelessly(_ replay: Replay) async throws {
        try await Wire.session { wire in
            let discovered = try await wire.result(of: replay.opening)
            #expect((discovered["supportedVersions"] as? [String])?.contains("2026-07-28") == true)
            let capabilities = try #require(discovered["capabilities"] as? [String: Any])
            #expect(capabilities["tools"] != nil)
            #expect(capabilities["prompts"] != nil)
            #expect(discovered["instructions"] as? String == LampMCPServerFactory.instructions)
            try await Self.serve(replay.later, on: wire, stateless: true, calls: replay.callsListModules)
        }
    }

    @Test(arguments: handshakeClients)
    func aclientThatInitializesIsServedAsBefore(_ replay: Replay) async throws {
        try await Wire.session { wire in
            let offered = (Wire.object(replay.opening)?["params"] as? [String: Any])?["protocolVersion"] as? String
            let initialized = try await wire.result(of: replay.opening)
            #expect(initialized["protocolVersion"] as? String == offered)
            #expect((initialized["serverInfo"] as? [String: Any])?["name"] as? String == "lamp-bible")
            let capabilities = try #require(initialized["capabilities"] as? [String: Any])
            #expect(capabilities["tools"] != nil)
            #expect(capabilities["prompts"] != nil)
            try await Self.serve(replay.later.isEmpty ? [
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_modules","arguments":{}}}"#,
            ] : replay.later, on: wire, stateless: false, calls: replay.callsListModules)
            // A tool that isn't Lamp's is the tool's error, for the model to
            // read, not the protocol's.
            let unknown = try await wire.result(
                of: #"{"jsonrpc":"2.0","id":"missing","method":"tools/call","params":{"name":"missing","arguments":{}}}"#
            )
            #expect(unknown["isError"] as? Bool == true)
        }
    }

    /// Sends a client's lines in order, a notification without waiting and
    /// a request for its reply, and checks what Lamp answers to each: its
    /// tools, its prompts, and `list_modules` called without an error. A
    /// request for anything else needs only an answer. The lines must list
    /// the tools, and call `list_modules` where `calls` says they do.
    private static func serve(_ lines: [String], on wire: Wire, stateless: Bool, calls: Bool) async throws {
        var listed = false, called = false
        for line in lines {
            let message = try #require(Wire.object(line), "not JSON: \(line)")
            let method = message["method"] as? String
            guard message["id"] != nil else {
                try await wire.send(line)
                continue
            }
            let params = message["params"] as? [String: Any]
            switch method {
            case "tools/list":
                let tools = try await wire.result(of: line)
                #expect((tools["tools"] as? [Any])?.count == LampMCPToolCatalog.tools(workspace: false).count)
                if stateless {
                    let info = (tools["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any]
                    #expect(info?["name"] as? String == "lamp-bible")
                }
                listed = true
            case "prompts/list":
                let prompts = try await wire.result(of: line)
                #expect(((prompts["prompts"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
                    == LampMCPPromptCatalog.prompts.map(\.name))
            case "tools/call" where params?["name"] as? String == "list_modules":
                let result = try await wire.result(of: line)
                #expect(result["isError"] == nil)
                #expect((result["structuredContent"] as? [String: Any])?["results"] as? [Any] != nil)
                called = true
            default:
                _ = try await wire.reply(to: line)
            }
        }
        #expect(listed, "the lines never list the tools")
        #expect(called == calls, "the lines \(calls ? "never call" : "call") list_modules")
    }

    /// Codex's handshake as it sends it, `experimental` capability and all,
    /// decodes as it is: the helper no longer mends it first.
    @Test func codexsHandshakeDecodesAsSent() throws {
        let request = try JSONDecoder().decode(
            Request<Initialize>.self, from: Data(Self.handshakeClients[0].opening.utf8)
        )
        #expect(request.params.clientInfo.name == "codex-mcp-client")
        #expect(request.params.protocolVersion == "2025-06-18")
        #expect(request.params.capabilities.experimental?["codex/auth-change"] == .object([:]))
    }

    /// Whatever a later revision opens with is answered as unknown, with its
    /// id, so a client can fall back to `initialize` rather than wait.
    @Test func anunknownMethodIsAnsweredAsOneAndTheClientCanStillInitialize() async throws {
        try await Wire.session { wire in
            let probe = try await wire.reply(to: #"{"jsonrpc":"2.0","id":"probe","method":"server/handshake-of-the-future"}"#)
            #expect((probe["error"] as? [String: Any])?["code"] as? Int == -32601)
            let initialized = try await wire.result(
                of: #"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"probe","version":"1"}}}"#
            )
            #expect((initialized["serverInfo"] as? [String: Any])?["name"] as? String == "lamp-bible")
        }
    }

    /// The helper over pipes the test owns, as a client starts it: a reply to
    /// each request, nothing on its output but JSON lines, and the end of its
    /// input the end of the server.
    @Test func servesJSONLinesOverStandardInputAndOutputUntilInputEnds() async throws {
        try await Stdio.session { stdio in
            let initialized = try await stdio.ask(Self.handshakeClients[0].opening)
            #expect(initialized["id"] as? Int == 0)
            #expect(initialized["result"] != nil)
            try stdio.write(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            let listed = try await stdio.ask(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
            #expect(listed["id"] as? Int == 1)
            #expect(listed["result"] != nil)

            try stdio.endInput()
            try await stdio.serving.value
            // Nothing more was written: no log line, no stray reply.
            let rest = try await stdio.lines.next()
            #expect(rest == nil, "after the replies: \(rest ?? "")")
        }
    }

    /// A request as long as the limit is served; one byte longer is not
    /// answered, and serving ends with the SDK's error.
    @Test func arequestAsLongAsTheLimitIsServedAndALongerOneEndsServing() async throws {
        let limit = 4096
        func padded(_ id: Int, to length: Int) -> String {
            let head = #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list""#
            return head + String(repeating: " ", count: length - head.utf8.count - 1) + "}"
        }
        #expect(padded(1, to: limit).utf8.count == limit)
        try await Stdio.session(longestRequest: limit) { stdio in
            _ = try await stdio.ask(Self.handshakeClients[0].opening)
            try stdio.write(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            let listed = try await stdio.ask(padded(1, to: limit))
            #expect(listed["id"] as? Int == 1)
            #expect(listed["result"] != nil)

            try stdio.write(padded(2, to: limit + 1))
            let rest = try await stdio.lines.next()
            #expect(rest == nil, "after the limit: \(rest ?? "")")
            // Ended already, by the long line; ending the input as well only
            // matters if it was served, so the wait below cannot hang.
            try stdio.endInput()
            await #expect(throws: MCPError.internalError("Message longer than \(limit) bytes")) {
                try await stdio.serving.value
            }
        }
        #expect(LampMCPServerFactory.longestRequest == 16 << 20)
    }

    /// Serving stops the server when the input ends and when the transport
    /// fails, so the transport has let go of its descriptors by the time
    /// `runStdio` returns, and its caller may close them.
    @Test(arguments: [false, true])
    func servingDisconnectsTheTransportHoweverItEnds(failing: Bool) async throws {
        let fixture = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture) }
        struct Broken: Error {}
        let server = await LampMCPServerFactory.makeServer(
            library: LampAgentLibrary(libraryRootURL: fixture),
            applicationSupportURL: nil
        )
        let transport = RecordingTransport()
        await transport.end(throwing: failing ? Broken() : nil)
        var threw = false
        do {
            try await LampMCPServerFactory.serve(server, on: transport)
        } catch {
            threw = true
        }
        #expect(threw == failing)
        #expect(await transport.disconnects == 1)
    }

    /// A session that fails while starting removes its library and stops
    /// the server it started before the failure reaches the test.
    @Test func asessionThatFailsToStartLeavesNothingBehind() async throws {
        struct Refused: Error {}
        var started: (fixture: URL, server: Server)?
        do {
            try await Wire.session(beforeConnecting: { fixture, server in
                started = (fixture, server)
                throw Refused()
            }) { _ in
                Issue.record("the session ran its body")
            }
            Issue.record("the session did not fail")
        } catch is Refused {}
        let (fixture, server) = try #require(started)
        #expect(!FileManager.default.fileExists(atPath: fixture.path))
        // Stopped: it starts again, where a server still running refuses at
        // once with `alreadyConnected`.
        let (_, again) = InMemoryTransport.makePair()
        try await server.start(transport: again)
        await server.stop()
    }

    @Test func atoolsOwnFailureIsAResultMarkedAsAnError() async throws {
        let result = try await LampMCPServerFactory.toolResult {
            throw LampMCPToolError.unknownTool("missing")
        }
        #expect(result.isError)
        guard case .text(let text, _, _) = result.content.first else {
            Issue.record("expected the failure as text")
            return
        }
        #expect(text == LampMCPToolError.unknownTool("missing").localizedDescription)
    }

    /// A cancelled call ends cancelled, and a protocol error stays the
    /// protocol's: neither is the tool reporting a failure.
    @Test func cancellationAndProtocolErrorsAreNotTheTools() async throws {
        await #expect(throws: CancellationError.self) {
            try await LampMCPServerFactory.toolResult { throw CancellationError() }
        }
        await #expect(throws: MCPError.invalidParams("bad")) {
            try await LampMCPServerFactory.toolResult { throw MCPError.invalidParams("bad") }
        }
    }

    // MARK: - The wire

    static func fixture() throws -> URL {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-replay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        return fixture
    }

    /// One client's end of a connection to the helper's server, over memory,
    /// used by one test at a time.
    /// The helper served over a pair of pipes, as `lamp-mcp` serves its
    /// client. When serving ends, however it ends, its output closes, so a
    /// reader waiting for a reply sees the end instead of waiting on.
    final class Stdio: @unchecked Sendable {
        let serving: Task<Void, Error>
        var lines: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator
        private let input: Pipe
        private let lock = NSLock()
        private var inputOpen = true

        private init(fixture: URL, longestRequest: Int) {
            let input = Pipe(), output = Pipe()
            self.input = input
            serving = Task {
                defer { try? output.fileHandleForWriting.close() }
                try await LampMCPServerFactory.runStdio(
                    library: LampAgentLibrary(libraryRootURL: fixture),
                    applicationSupportURL: nil,
                    input: FileDescriptor(rawValue: input.fileHandleForReading.fileDescriptor),
                    output: FileDescriptor(rawValue: output.fileHandleForWriting.fileDescriptor),
                    longestRequest: longestRequest
                )
            }
            lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        }

        /// Runs `body` against a fresh helper, and on every way out ends its
        /// input and waits for it to stop, so a failure cannot leave it
        /// serving.
        static func session(
            longestRequest: Int = LampMCPServerFactory.longestRequest,
            _ body: (Stdio) async throws -> Void
        ) async throws {
            let fixture = try LampMCPClientReplayTests.fixture()
            defer { try? FileManager.default.removeItem(at: fixture) }
            let stdio = Stdio(fixture: fixture, longestRequest: longestRequest)
            do {
                try await body(stdio)
            } catch {
                stdio.serving.cancel()
                try? stdio.endInput()
                _ = await stdio.serving.result
                throw error
            }
            try? stdio.endInput()
            _ = await stdio.serving.result
        }

        func write(_ line: String) throws {
            // A write to a reader that has gone throws EPIPE rather than ending
            // this whole test process with SIGPIPE.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }

        /// Sends a request and reads one line back: the reply, as the helper
        /// answers requests one at a time here.
        func ask(_ line: String) async throws -> [String: Any] {
            try write(line)
            let reply = try #require(try await lines.next(), "serving ended before the reply")
            return try #require(Wire.object(reply))
        }

        /// Closes the helper's input, once.
        func endInput() throws {
            let open = lock.withLock { () -> Bool in
                defer { inputOpen = false }
                return inputOpen
            }
            if open { try input.fileHandleForWriting.close() }
        }
    }

    /// A transport whose input the test ends, counting its disconnects.
    actor RecordingTransport: Transport {
        nonisolated let logger = Logger(label: "lamp.test.transport")
        private let incoming: AsyncThrowingStream<Data, Error>
        private let feed: AsyncThrowingStream<Data, Error>.Continuation
        private(set) var disconnects = 0

        init() {
            let pair = AsyncThrowingStream<Data, Error>.makeStream()
            incoming = pair.stream
            feed = pair.continuation
        }

        func end(throwing error: Error?) { feed.finish(throwing: error) }
        func connect() async throws {}
        func disconnect() async {
            disconnects += 1
            feed.finish()
        }
        func send(_ data: Data, options: TransportSendOptions) async throws {}
        func receive() async -> AsyncThrowingStream<Data, Error> { incoming }
    }

    final class Wire {
        private let server: Server
        private let client: InMemoryTransport
        private var replies: AsyncThrowingStream<Data, any Error>.AsyncIterator

        private init(server: Server, client: InMemoryTransport,
                     replies: AsyncThrowingStream<Data, any Error>.AsyncIterator) {
            self.server = server
            self.client = client
            self.replies = replies
        }

        /// Runs `body` against the server as the helper makes it, reading an
        /// empty library and none of the person's own settings. The library
        /// is removed, and whatever was started is stopped, however this
        /// ends: in `body`, or in starting before it. `beforeConnecting`
        /// runs once the server has started, for a test of that.
        static func session(
            beforeConnecting: (URL, Server) async throws -> Void = { _, _ in },
            _ body: (Wire) async throws -> Void
        ) async throws {
            let fixture = try LampMCPClientReplayTests.fixture()
            defer { try? FileManager.default.removeItem(at: fixture) }
            let server = await LampMCPServerFactory.makeServer(
                library: LampAgentLibrary(libraryRootURL: fixture),
                applicationSupportURL: nil
            )
            let (client, serverSide) = InMemoryTransport.makePair()
            let wire: Wire
            do {
                try await server.start(transport: serverSide)
                try await beforeConnecting(fixture, server)
                try await client.connect()
                wire = Wire(server: server, client: client,
                            replies: await client.receive().makeAsyncIterator())
            } catch {
                await server.stop()
                await client.disconnect()
                throw error
            }
            do {
                try await body(wire)
            } catch {
                await wire.stop()
                throw error
            }
            await wire.stop()
        }

        func stop() async {
            await server.stop()
            await client.disconnect()
        }

        func send(_ line: String) async throws {
            try await client.send(Data(line.utf8))
        }

        /// The reply to `line`, matched by its id, which may be a number or a
        /// string. Anything else the server sends meanwhile is passed over.
        func reply(to line: String) async throws -> [String: Any] {
            let id = try #require(Self.object(line)?["id"] as? NSObject)
            try await send(line)
            while let message = try await replies.next() {
                guard let object = Self.object(message), object["method"] == nil,
                      (object["id"] as? NSObject)?.isEqual(id) == true else { continue }
                return object
            }
            throw StreamEnded()
        }

        struct StreamEnded: Error {}

        /// The result of `line`, which must not be an error.
        func result(of line: String) async throws -> [String: Any] {
            let reply = try await reply(to: line)
            #expect(reply["error"] == nil, "\(reply["error"] ?? "")")
            return try #require(reply["result"] as? [String: Any])
        }

        static func object(_ line: String) -> [String: Any]? { object(Data(line.utf8)) }

        static func object(_ data: Data) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
    }
}
