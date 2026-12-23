import Foundation
import Testing

/// The verdict of `scripts/check-mcp-clients.py` (`Result.verdict`), judged
/// on the recorders' logs of real runs: agy 1.6.1, Claude Code 2.1.354,
/// Codex 0.177.1 and OpenCode 2.5.1, each with `--call`, kept verbatim in
/// `Tests/Fixtures/ClientCheck`. They ended lamp-mcp three ways (agy closed
/// its input, Claude Code sent SIGINT, Codex SIGTERM), and OpenCode never
/// called, stopped at its free-usage limit. Their recorder predates the end
/// record's `outputComplete`; each is read as complete, since every request in
/// it was answered.
///
/// Each row takes one of those runs and changes one thing, and names the
/// observations the verdict must then fail, by their numbers in the script's
/// header. A row whose change breaks no observation must pass: the verdict
/// fails what it was not shown, and only that.
struct ClientCheckVerdictTests {
    static let expected: [String: [Int]] = [
        // As recorded.
        "agy as recorded": [],
        "Claude Code as recorded": [],
        "Codex as recorded": [],
        "OpenCode as recorded, without --call": [],
        "OpenCode as recorded, with --call": [5],
        // 1. How lamp-mcp ended.
        "no lamp-mcp at all": [1, 2, 3, 4, 5],
        "its end not recorded": [1],
        "exited 0 with its input open and no signal": [1],
        "exited 0 after a signal it was passed": [],
        "exited 64": [1],
        "died by TERM its recorder did not pass on": [1],
        "died by INT when only TERM was passed on": [1],
        "died by SEGV": [1],
        "died by HUP it was passed": [],
        "died by KILL": [],
        "died by PIPE": [],
        "one of two processes not recorded": [1],
        "its output still open when the recorder stopped waiting": [1],
        // 2. What lamp-mcp wrote.
        "a line that is not JSON": [2],
        "a bare JSON number": [2],
        "a reply written twice": [2],
        "a reply to an id never asked": [2],
        "a request written to the client": [2],
        "an error that is not an object": [2],
        "an error whose code is not an integer": [2],
        "an error with no message": [2],
        "a line that is not UTF-8": [2],
        "a line ended by a carriage return and a newline": [2],
        "a reply holding NaN": [2, 3],
        "two replies on one line split by U+2028": [2, 3],
        "a request holding U+2028 in a string": [],
        // 3. Every request answered, a served one with a result.
        "a request never answered": [3],
        "an id asked twice and answered once": [3],
        "an id asked twice and answered twice": [],
        "an id asked twice and answered with an error the second time": [3],
        "prompts/list answered with an error": [3],
        "an unserved method answered with an error": [],
        // 4. The tools.
        "tools/list gave no tools": [4],
        "tools/list gave only null": [4],
        "tools/list gave a tool with an empty name": [4],
        "tools/list asked twice and the second reply gave no tools": [4],
        // 5. The call.
        "list_modules answered isError": [5],
        "list_modules answered input_required": [5],
        "list_modules answered with a task": [5],
        "list_modules answered with an image block": [5],
        "list_modules answered with no content": [5],
        "list_modules answered with a JSON-RPC error": [3, 5],
        "list_modules asked twice and the second reply isError": [5],
        // 6. How far the client got.
        "the client exited 1": [6],
        "the check said nothing of how far it got": [6],
    ]

    @Test func eachObservationKnockedOutFailsAndNothingElse() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let script = tests.deletingLastPathComponent().appendingPathComponent("scripts/check-mcp-clients.py")
        let fixtures = tests.appendingPathComponent("Fixtures/ClientCheck")
        let process = Process()
        let output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-B", "-c", Self.rows, script.path, fixtures.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(said)")
        let failed = try JSONDecoder().decode([String: [Int]].self, from: data)
        #expect(Set(failed.keys) == Set(Self.expected.keys))
        for (row, observations) in Self.expected.sorted(by: { $0.key < $1.key }) {
            #expect(failed[row] == observations, "\(row)")
        }
    }

    /// The rows, in Python: each is a run as `exchanges` reads it from the
    /// fixtures, with one change, judged by `Result.verdict`. Printed as the
    /// numbers of the observations each fails.
    static let rows = #"""
        import atexit, copy, importlib.util, json, shutil, sys, tempfile
        from pathlib import Path
        spec = importlib.util.spec_from_file_location("check_mcp_clients", sys.argv[1])
        check = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = check
        spec.loader.exec_module(check)
        # The fixtures, each end given `outputComplete` (see above), in a folder of their own.
        # Removed however the rows end, a failed assertion included.
        scratch = tempfile.mkdtemp()
        atexit.register(shutil.rmtree, scratch, True)
        fixtures = Path(scratch) / "ClientCheck"
        shutil.copytree(sys.argv[2], fixtures)
        for path in fixtures.glob("*/end.*.json"):
            end = json.loads(path.read_text())
            assert "outputComplete" not in end
            path.write_text(json.dumps({**end, "outputComplete": True}))
        recorded = {client: check.exchanges(fixtures / client) for client in ["agy", "claude", "codex", "opencode"]}
        assert all(len(found) == 1 and found[0].end for found in recorded.values()), "a fixture did not read whole"

        def claude():
            return copy.deepcopy(recorded["claude"][0])

        def ended(**fields):
            exchange = claude()
            exchange.end = {"exit": None, "signal": None, "inputEnded": False, "signalsForwarded": [],
                            "outputComplete": True, **fields}
            return [exchange]

        def wrote(*lines):
            exchange = claude()
            exchange.received_lines += [line if isinstance(line, str) else json.dumps(line) for line in lines]
            return [exchange]

        def replied(request_id, change):
            """Claude's run with its reply to `request_id` changed: `change` takes the
            reply and gives what to write instead, or None to write nothing."""
            exchange = claude()
            lines = []
            for line in exchange.received_lines:
                message = json.loads(line)
                if message.get("id") == request_id:
                    message = change(message)
                    if message is None:
                        continue
                    line = json.dumps(message)
                lines.append(line)
            exchange.received_lines = lines
            return [exchange]

        def result(**fields):
            return lambda reply: {**reply, "result": {**reply["result"], **fields}}

        def asked_unserved():
            exchange = claude()
            exchange.sent.append({"jsonrpc": "2.0", "id": 7, "method": "resources/list", "params": {}})
            exchange.received_lines.append(json.dumps(
                {"jsonrpc": "2.0", "id": 7, "error": {"code": -32601, "message": "Method not found"}}))
            return [exchange]

        def ended_unrecorded():
            exchange = claude()
            exchange.end = None
            return [exchange]

        def unserved_error(error):
            exchange = asked_unserved()[0]
            exchange.received_lines[-1] = json.dumps({"jsonrpc": "2.0", "id": 7, "error": error})
            return [exchange]

        def asked_again(answers, method="prompts/list", change=lambda reply: reply):
            """Claude's run with its `method` request sent again under the same id, and
            answered `answers` times in all, the later replies changed by `change`."""
            exchange = claude()
            index = next(i for i, m in enumerate(exchange.sent) if m.get("method") == method)
            exchange.sent.insert(index + 1, copy.deepcopy(exchange.sent[index]))
            reply = next(json.loads(l) for l in exchange.received_lines
                         if json.loads(l).get("id") == exchange.sent[index]["id"])
            exchange.received_lines += [json.dumps(change(reply))] * (answers - 1)
            return [exchange]

        def with_nan():
            """Claude's run with its reply to prompts/list holding NaN, which Python reads
            and a client's JSON parser does not."""
            exchange = claude()
            exchange.received_lines = [line.replace('"cacheScope":"private"', '"cacheScope":NaN', 1)
                                       if json.loads(line).get("id") == prompts_list else line
                                       for line in exchange.received_lines]
            assert any("NaN" in line for line in exchange.received_lines)
            return [exchange]

        def as_written(change):
            """Claude's run read back from disk after `change` rewrote its two transcripts,
            each given and returned as bytes."""
            with tempfile.TemporaryDirectory() as folder:
                copied = Path(folder) / "claude"
                shutil.copytree(fixtures / "claude", copied)
                sent, received = next(copied.glob("sent.*")), next(copied.glob("received.*"))
                data = change(sent.read_bytes(), received.read_bytes())
                sent.write_bytes(data[0])
                received.write_bytes(data[1])
                return check.exchanges(copied)

        def joined(sent, received):
            lines = received.split(b"\n")
            return sent, b"\n".join([lines[0] + "\u2028".encode() + lines[1]] + lines[2:])

        def separated(sent, received):
            lines = sent.split(b"\n")
            index = next(i for i, l in enumerate(lines) if b'"prompts/list"' in l)
            message = json.loads(lines[index])
            message["params"]["note"] = "a\u2028b"
            lines[index] = json.dumps(message, ensure_ascii=False).encode()
            assert "\u2028".encode() in lines[index]
            return b"\n".join(lines), received

        def in_a_reply(old, new):
            """Changes the bytes `old`, once, in Claude's reply to prompts/list."""
            def change(sent, received):
                lines = received.split(b"\n")
                index = next(i for i, l in enumerate(lines) if l and json.loads(l).get("id") == prompts_list)
                assert old in lines[index]
                lines[index] = lines[index].replace(old, new, 1)
                return sent, b"\n".join(lines)
            return change

        def twice():
            first, second = claude(), claude()
            second.end = None
            return [first, second]

        tools_call = next(r["id"] for r in recorded["claude"][0].requests() if r["method"] == "tools/call")
        prompts_list = next(r["id"] for r in recorded["claude"][0].requests() if r["method"] == "prompts/list")
        tools_list = next(r["id"] for r in recorded["claude"][0].requests() if r["method"] == "tools/list")
        reached = check.Reached("")
        rows = {
            "agy as recorded": (recorded["agy"], True, reached),
            "Claude Code as recorded": (recorded["claude"], True, reached),
            "Codex as recorded": (recorded["codex"], True, reached),
            "OpenCode as recorded, without --call": (recorded["opencode"], False, reached),
            "OpenCode as recorded, with --call": (recorded["opencode"], True, reached),
            "no lamp-mcp at all": ([], True, reached),
            "its end not recorded": (ended_unrecorded(), True, reached),
            "exited 0 with its input open and no signal": (ended(exit=0), True, reached),
            "exited 0 after a signal it was passed": (ended(exit=0, signalsForwarded=["SIGTERM"]), True, reached),
            "exited 64": (ended(exit=64, inputEnded=True), True, reached),
            "died by TERM its recorder did not pass on": (ended(signal=15), True, reached),
            "died by INT when only TERM was passed on": (ended(signal=2, signalsForwarded=["SIGTERM"]), True, reached),
            "died by SEGV": (ended(signal=11), True, reached),
            "died by HUP it was passed": (ended(signal=1, signalsForwarded=["SIGHUP"]), True, reached),
            "died by KILL": (ended(signal=9), True, reached),
            "died by PIPE": (ended(signal=13), True, reached),
            "one of two processes not recorded": (twice(), True, reached),
            "a line that is not JSON": (wrote("lamp-mcp: starting"), True, reached),
            "a bare JSON number": (wrote("5"), True, reached),
            "a reply written twice": (wrote(claude().received_lines[-1]), True, reached),
            "a reply to an id never asked": (wrote({"jsonrpc": "2.0", "id": 99, "result": {}}), True, reached),
            "a request written to the client": (wrote({"jsonrpc": "2.0", "id": 5, "method": "roots/list"}), True, reached),
            "an error that is not an object": (unserved_error("Method not found"), True, reached),
            "an error whose code is not an integer": (unserved_error({"code": "-32601", "message": "x"}), True, reached),
            "an error with no message": (unserved_error({"code": -32601}), True, reached),
            "a line that is not UTF-8": (as_written(in_a_reply(b'"private"', b'"priv\xffte"')), True, reached),
            "a line ended by a carriage return and a newline": (as_written(in_a_reply(b'"ttlMs":0}}', b'"ttlMs":0}}\r')), True, reached),
            "its output still open when the recorder stopped waiting": (ended(signal=2, signalsForwarded=["SIGINT"],
                                                                               outputComplete=False), True, reached),
            "a reply holding NaN": (with_nan(), True, reached),
            "two replies on one line split by U+2028": (as_written(joined), True, reached),
            "a request holding U+2028 in a string": (as_written(separated), True, reached),
            "a request never answered": (replied(prompts_list, lambda reply: None), True, reached),
            "an id asked twice and answered once": (asked_again(1), True, reached),
            "an id asked twice and answered twice": (asked_again(2), True, reached),
            "an id asked twice and answered with an error the second time": (asked_again(2, change=lambda reply: {
                "jsonrpc": "2.0", "id": reply["id"], "error": {"code": -32603, "message": "Internal error"}}), True, reached),
            "tools/list asked twice and the second reply gave no tools": (
                asked_again(2, "tools/list", result(tools=[])), True, reached),
            "list_modules asked twice and the second reply isError": (
                asked_again(2, "tools/call", result(isError=True)), True, reached),
            "prompts/list answered with an error": (replied(prompts_list, lambda reply: {
                "jsonrpc": "2.0", "id": reply["id"], "error": {"code": -32603, "message": "Internal error"}}), True, reached),
            "an unserved method answered with an error": (asked_unserved(), True, reached),
            "tools/list gave no tools": (replied(tools_list, result(tools=[])), True, reached),
            "tools/list gave only null": (replied(tools_list, result(tools=[None])), True, reached),
            "tools/list gave a tool with an empty name": (replied(tools_list, result(tools=[{"name": ""}])), True, reached),
            "list_modules answered isError": (replied(tools_call, result(isError=True)), True, reached),
            "list_modules answered input_required": (replied(tools_call, result(resultType="input_required")), True, reached),
            "list_modules answered with a task": (replied(tools_call, result(task={"taskId": "t1"})), True, reached),
            "list_modules answered with an image block": (replied(tools_call, lambda reply: result(
                content=reply["result"]["content"] + [{"type": "image", "data": "", "mimeType": "image/png"}])(reply)),
                True, reached),
            "list_modules answered with no content": (replied(tools_call, result(content=[])), True, reached),
            "list_modules answered with a JSON-RPC error": (replied(tools_call, lambda reply: {
                "jsonrpc": "2.0", "id": reply["id"], "error": {"code": -32603, "message": "Internal error"}}), True, reached),
            "the client exited 1": (recorded["claude"], True, check.Failure("claude exited 1: ")),
            "the check said nothing of how far it got": (recorded["claude"], True, ""),
        }
        print(json.dumps({name: sorted(int(reason.split(".")[0]) for reason in
                                       check.Result("client", "1", exchanges, note=note).verdict(calls))
                          for name, (exchanges, calls, note) in rows.items()}))
        """#
}
