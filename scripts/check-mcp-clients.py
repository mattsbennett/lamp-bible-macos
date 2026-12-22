#!/usr/bin/env python3
"""Check that every agent CLI installed here still gets Lamp's tools from lamp-mcp.

Each CLI is started against lamp-mcp behind a recorder that keeps both sides of the
conversation, and the script reports how the CLI opened (its first methods and the MCP
revisions it offered), whether it was given Lamp's tools, and any request lamp-mcp never
answered. That last is the failure that hides: a client left waiting gives up and carries
on without the tools, saying nothing (Antigravity did, on MCP 2026-07-28's
`server/discover`, until Mac dc97a27).

The openings are compared with scripts/mcp-client-handshakes.json. A changed opening is
reported rather than failed: copy the new messages from the transcript into
LampMCPClientReplayTests as a verbatim fixture, then record it with --update.

With --call, each CLI is also asked to call Lamp's `list_modules` tool, and passes only
when lamp-mcp answered that call with a result that is not an error. Every CLI then sends
a prompt: Antigravity over ACP, with Lamp's answer to its permission request, in either of
the shapes it asks in (`mcp_lamp_list_modules`, or from 1.6.1 `call_mcp_tool` naming the
server and the tool); OpenCode through `opencode run`, as Lamp's reader chats start it.
Each CLI's own lines, from its first up to that call, are written beside its transcript as
`fixture.jsonl`, verbatim, for the replay tests.

    scripts/check-mcp-clients.py                 # every CLI found on PATH
    scripts/check-mcp-clients.py --only agy,codex
    scripts/check-mcp-clients.py --no-prompt     # only those that open without a model call
    scripts/check-mcp-clients.py --call --keep   # each calls list_modules; keep the lines
    scripts/check-mcp-clients.py --update        # record today's openings as the baseline

The CLIs are started the way Lamp starts them, with only lamp-mcp configured, against an
empty library in a temporary folder. lamp-mcp runs with a home of its own there too
(CFFIXED_USER_HOME and HOME), so it reads no descriptor, settings or writing requests from
the reader's Application Support and writes none there; the CLIs keep the reader's home,
where they are signed in. Without --call, Antigravity is checked over ACP by
starting a session, and OpenCode with `opencode mcp list`; neither sends a prompt. Claude
Code and Codex each answer a one-word prompt, which spends a little of the reader's quota;
--call spends a little more, on every CLI. Run it after a CLI updates and before an install.
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
BASELINE = REPO / "scripts" / "mcp-client-handshakes.json"
INSTALLED_HELPER = Path.home() / "Applications/Lamp Bible.app/Contents/Helpers/lamp-mcp"
BUILT_HELPER = REPO / ".build/debug/lamp-mcp"
PROMPT = "Reply with the single word OK."
CALLED_TOOL = "list_modules"
CALL_PROMPT = (f"Call the {CALLED_TOOL} tool of the MCP server named lamp once, with no arguments, "
               "then reply with the single word OK.")
# Tools whose answer is text: a result without a text block is not their answer.
TEXT_TOOLS = {CALLED_TOOL}
CLIENTS = ["agy", "claude", "codex", "opencode"]
NEEDS_PROMPT = {"claude", "codex"}
TIMEOUT = 180


@dataclass
class Exchange:
    """One lamp-mcp process: what the client sent and what came back."""

    sent: list[dict] = field(default_factory=list)
    received: list[dict] = field(default_factory=list)
    # What the client wrote, line for line as it wrote it, for verbatim fixtures.
    sent_lines: list[str] = field(default_factory=list)

    def requests(self) -> list[dict]:
        return [m for m in self.sent if isinstance(m, dict) and "method" in m and "id" in m]

    def reply(self, request_id) -> dict | None:
        return next((m for m in self.received
                     if isinstance(m, dict) and m.get("id") == request_id and "method" not in m), None)

    def tool_count(self) -> int | None:
        for request in self.requests():
            if request["method"] == "tools/list":
                reply = self.reply(request["id"])
                if reply and "result" in reply:
                    return len(reply["result"].get("tools", []))
        return None

    def call(self, tool: str) -> tuple[int, str] | None:
        """Where the client called `tool` (its index among the lines sent), and how it
        went: "ok" for a result that is not an error, else why not. None if never called."""
        for index, message in enumerate(self.sent):
            if not isinstance(message, dict) or message.get("method") != "tools/call" or "id" not in message:
                continue
            params = message.get("params")
            if not isinstance(params, dict) or params.get("name") != tool:
                continue
            reply = self.reply(message["id"])
            if reply is None:
                return index, "unanswered"
            if "error" in reply:
                error = reply["error"]
                if not isinstance(error, dict):
                    return index, f"error {json.dumps(error)[:200]}"
                return index, f'error {error.get("code")}: {error.get("message")}'
            result = reply.get("result")
            problem = tool_result_problem(result, needs_text=tool in TEXT_TOOLS)
            if problem:
                return index, f"not a tool result: {problem}"
            if result.get("isError"):
                text = " ".join(block["text"] for block in result["content"] if block["type"] == "text")
                return index, f"isError: {text[:200]}"
            return index, "ok"
        return None


# What each kind of content block must carry, as MCP defines them: a name and the type its
# value must have. A resource's own fields are checked by `block_problem`.
BLOCK_FIELDS: dict[str, dict[str, type]] = {
    "text": {"text": str},
    "image": {"data": str, "mimeType": str},
    "audio": {"data": str, "mimeType": str},
    "resource_link": {"uri": str, "name": str},
    "resource": {"resource": dict},
}


def block_problem(block) -> str | None:
    """Why `block` is not a content block MCP defines, or None when it is."""
    if not isinstance(block, dict):
        return "a content block that is not an object"
    kind = block.get("type")
    if not isinstance(kind, str):
        return "a content block without a type"
    fields = BLOCK_FIELDS.get(kind)
    if fields is None:
        return f"a content block of unknown type {json.dumps(kind)[:40]}"
    for name, wanted in fields.items():
        if not isinstance(block.get(name), wanted):
            return f"a {kind} block without a {'string' if wanted is str else 'object'} {name}"
    if kind == "resource":
        resource = block["resource"]
        if not isinstance(resource.get("uri"), str):
            return "a resource block whose resource has no string uri"
        if not (isinstance(resource.get("text"), str) or isinstance(resource.get("blob"), str)):
            return "a resource block whose resource has neither a string text nor a string blob"
    for name in ("annotations", "_meta"):
        if name in block and not isinstance(block[name], dict):
            return f"a {kind} block whose {name} is not an object"
    return None


def tool_result_problem(result, needs_text: bool = False) -> str | None:
    """Why `result` is not a `tools/call` result as MCP shapes one, or None when it is: an
    object whose `content` is a list of the blocks MCP defines, each with the fields its type
    needs, with `isError`, if there, true or false and `structuredContent`, if there, an
    object. With `needs_text`, a result that is not an error must also say it in text."""
    if not isinstance(result, dict):
        return "no result object" if result is None else f"a {type(result).__name__}, not an object"
    content = result.get("content")
    if not isinstance(content, list):
        return "no content list"
    for block in content:
        problem = block_problem(block)
        if problem:
            return problem
    if "isError" in result and not isinstance(result["isError"], bool):
        return "isError is not true or false"
    if "structuredContent" in result and not isinstance(result["structuredContent"], dict):
        return "structuredContent is not an object"
    if needs_text and not result.get("isError") and not any(block["type"] == "text" for block in content):
        return "no text block"
    return None


@dataclass
class Result:
    client: str
    version: str
    exchanges: list[Exchange]
    skipped: str | None = None
    note: str = ""

    def best(self) -> Exchange | None:
        listed = [e for e in self.exchanges if e.tool_count() is not None]
        pool = listed or self.exchanges
        return max(pool, key=lambda e: len(e.sent), default=None)

    def opening(self) -> dict:
        exchange = self.best()
        if exchange is None:
            return {}
        methods, offered = [], []
        for message in exchange.sent:
            method = message.get("method")
            if method is None or method.startswith("notifications/"):
                continue
            if method == "tools/list":
                break
            methods.append(method)
            params = message.get("params") or {}
            version = params.get("protocolVersion") or (params.get("_meta") or {}).get(
                "io.modelcontextprotocol/protocolVersion")
            if version and version not in offered:
                offered.append(version)
        return {"methods": methods, "protocolVersions": offered}

    def call_outcome(self, tool: str) -> str:
        """"ok" when any of the client's lamp-mcp processes answered `tool` with a
        result that is not an error, else what went wrong."""
        outcomes = [c[1] for c in (e.call(tool) for e in self.exchanges) if c is not None]
        if "ok" in outcomes:
            return "ok"
        return outcomes[0] if outcomes else "never called"

    def fixture_lines(self, tool: str) -> list[str]:
        """The client's own lines, verbatim, from its first through its call of `tool`
        (or through everything it sent, when it never called it)."""
        for exchange in self.exchanges:
            found = exchange.call(tool)
            if found is not None and found[1] == "ok":
                return exchange.sent_lines[:found[0] + 1]
        exchange = self.best()
        return exchange.sent_lines if exchange else []

    def unanswered(self) -> list[str]:
        missing = []
        for exchange in self.exchanges:
            for request in exchange.requests():
                if exchange.reply(request["id"]) is None:
                    missing.append(f'{request["method"]} (id {request["id"]})')
        return missing


def read_jsonl(path: Path) -> list[dict]:
    return [message for _, message in read_lines(path)]


def read_lines(path: Path) -> list[tuple[str, dict]]:
    """Each JSON line with the text it was read from."""
    if not path.exists():
        return []
    lines = []
    for line in path.read_text(errors="replace").splitlines():
        try:
            lines.append((line, json.loads(line)))
        except json.JSONDecodeError:
            pass
    return lines


def recorder(directory: Path, helper: Path, home: Path) -> Path:
    """A stand-in for lamp-mcp that keeps both directions, one pair of files per process,
    and runs lamp-mcp in `home` rather than the reader's: Foundation takes the user's
    Library, and so Application Support, from CFFIXED_USER_HOME."""
    script = directory / "lamp-mcp-recorder"
    script.write_text(
        "#!/bin/bash\n"
        f'dir={json.dumps(str(directory))}\n'
        f'export CFFIXED_USER_HOME={json.dumps(str(home))} HOME={json.dumps(str(home))}\n'
        'tee -a "$dir/sent.$$.jsonl" | '
        f'{json.dumps(str(helper))} "$@" 2>>"$dir/stderr.$$.log" | '
        'tee -a "$dir/received.$$.jsonl"\n'
    )
    script.chmod(0o755)
    return script


def exchanges(directory: Path) -> list[Exchange]:
    found = []
    for sent in sorted(directory.glob("sent.*.jsonl")):
        pid = sent.name.split(".")[1]
        lines = read_lines(sent)
        found.append(Exchange([m for _, m in lines], read_jsonl(directory / f"received.{pid}.jsonl"),
                              [l for l, _ in lines]))
    return found


def child_environment() -> dict:
    # A CLI started from a Claude Code shell otherwise runs as that session's child.
    return {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}


def run(command: list[str], cwd: Path, input: str | None = None) -> tuple[int | None, str]:
    try:
        done = subprocess.run(command, cwd=cwd, env=child_environment(),
                              stdin=subprocess.DEVNULL if input is None else None, input=input,
                              capture_output=True, text=True, timeout=TIMEOUT)
        return done.returncode, (done.stdout + done.stderr)[-600:]
    except subprocess.TimeoutExpired:
        return None, f"timed out after {TIMEOUT}s"


def version_of(client: str) -> str:
    try:
        out = subprocess.run([client, "--version"], capture_output=True, text=True, timeout=30,
                             stdin=subprocess.DEVNULL, env=child_environment())
        return (out.stdout or out.stderr).strip().splitlines()[0]
    except Exception:
        return "?"


def check_claude(work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    config = work / "mcp.json"
    config.write_text(json.dumps({"mcpServers": {"lamp": {"type": "stdio", "command": str(server), "args": arguments}}}))
    # The prompt goes before the flags: some swallow the arguments after them.
    command = ["claude", "-p", CALL_PROMPT if calls else PROMPT, "--mcp-config", str(config),
               "--strict-mcp-config", "--model", "haiku"]
    if calls:
        # As a reader chat starts it: no tools of its own, and Lamp's allowed unasked.
        command += ["--permission-mode", "dontAsk", "--tools", "",
                    "--allowedTools", f"mcp__lamp__{CALLED_TOOL}"]
    status, tail = run(command, work)
    return "" if status == 0 else f"exit {status}: {tail}"


def check_codex(work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    quoted = lambda value: json.dumps(value)
    # Approved as Lamp's own configuration approves them (AgentMCPConfigurationSupport).
    approval = ',default_tools_approval_mode="approve"' if calls else ""
    table = (f"mcp_servers={{lamp={{command={quoted(str(server))},"
             f"args=[{', '.join(quoted(a) for a in arguments)}],required=true{approval}}}}}")
    status, tail = run(["codex", "exec", "--skip-git-repo-check", "-s", "read-only", "-c", table,
                        CALL_PROMPT if calls else PROMPT], work)
    return "" if status == 0 else f"exit {status}: {tail}"


def major_version(client: str) -> int | None:
    digits = "".join(c if c.isdigit() or c == "." else " " for c in version_of(client)).split()
    try:
        return int(digits[0].split(".")[0]) if digits else None
    except ValueError:
        return None


def check_opencode(work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    if calls:
        return call_opencode(work, server, arguments)
    (work / "opencode.json").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "mcp": {"lamp": {"type": "local", "command": [str(server), *arguments], "enabled": True}},
    }))
    # Not `opencode run`: OpenCode connects to its MCP servers lazily, and a short
    # prompt is answered before it has. `mcp list` has its background server open the
    # project, which connects them, though often only after the command has returned.
    status, tail = run(["opencode", "mcp", "list"], work)
    deadline = time.time() + 30
    while time.time() < deadline and not any(e.tool_count() is not None for e in exchanges(work)):
        time.sleep(0.5)
    return "" if status == 0 else f"exit {status}: {tail}"


def call_opencode(work: Path, server: Path, arguments: list[str]) -> str:
    """`opencode run`, as Lamp's reader chat starts it: Lamp's server with Code Mode off
    (readOnlyOpenCodeJSON), and an agent that may call Lamp's `list_modules` and nothing
    else, as Claude is allowed only that tool here."""
    command = [str(server), *arguments]
    if (major_version("opencode") or 1) >= 2:
        config = {
            "$schema": "https://opencode.ai/config.json",
            "mcp": {"servers": {"lamp": {"type": "local", "command": command, "codemode": False}}},
            "agents": {"lamp-check": {
                "description": "Calls one Lamp tool", "mode": "primary",
                "permissions": [{"action": "*", "resource": "*", "effect": "deny"},
                                {"action": f"lamp_{CALLED_TOOL}", "resource": "*", "effect": "allow"}]}},
        }
    else:
        config = {
            "$schema": "https://opencode.ai/config.json",
            "mcp": {"lamp": {"type": "local", "command": command, "enabled": True}},
            "agent": {"lamp-check": {"description": "Calls one Lamp tool", "mode": "primary",
                                     "permission": {"*": "deny", f"lamp_{CALLED_TOOL}": "allow"}}},
        }
    (work / "opencode.json").write_text(json.dumps(config))
    # The prompt goes on standard input, as Lamp gives it (AgentChatLaunchArguments).
    status, tail = run(["opencode", "run", "--format", "json", "--agent", "lamp-check"], work, input=CALL_PROMPT)
    return "" if status == 0 else f"exit {status}: {tail}"


def permission_answer(params: dict) -> dict:
    """Lamp's answer to agy's `session/request_permission` for this check: allow once
    the call of Lamp's tool, in either shape agy asks in, and turn down anything else
    (AgentACPRun.decide)."""
    options = params.get("options") or []
    option = lambda kind: next((o.get("optionId") for o in options if o.get("kind") == kind), None)
    call = params.get("toolCall") or {}
    name = call.get("name")
    allowed = name == f"mcp_lamp_{CALLED_TOOL}"
    if name == "call_mcp_tool":
        # From agy 1.6.1: one generic tool, naming the server and the tool in its input.
        # Both copies of the input must agree.
        given = call.get("rawInput") or {}
        args = call.get("args")
        allowed = (given.get("ServerName") == "lamp" and given.get("ToolName") == CALLED_TOOL
                   and (args is None or (args.get("ServerName") == "lamp" and args.get("ToolName") == CALLED_TOOL)))
    chosen = option("allow_once") if allowed else (option("reject_once") or option("reject_always"))
    if chosen is None:
        return {"outcome": {"outcome": "cancelled"}}
    return {"outcome": {"outcome": "selected", "optionId": chosen}}


AGY_SETTINGS = Path(".gemini") / "antigravity-cli" / "settings.json"
AGY_REFUSAL = ("Your Antigravity settings (~/.gemini/antigravity-cli/settings.json) let it %s without "
               "asking, so Lamp can’t keep a reader chat read-only with it. Choose another provider for "
               "reader chats, or remove that setting.")


def swift_trimmed(text: str) -> str:
    """`trimmingCharacters(in: .whitespaces)`: tabs and Unicode space separators, not line ends."""
    spaces = lambda c: c == "\t" or unicodedata.category(c) == "Zs"
    start, end = 0, len(text)
    while start < end and spaces(text[start]):
        start += 1
    while end > start and spaces(text[end - 1]):
        end -= 1
    return text[start:end]


def agy_rule_parts(rule: str) -> tuple[str, str]:
    """`AgentACPRun.ruleParts`: a rule's action, lowercased, and its target."""
    trimmed = swift_trimmed(rule)
    open_index = trimmed.find("(")
    if open_index < 0 or not trimmed.endswith(")"):
        return trimmed.lower(), ""
    return trimmed[:open_index].lower(), trimmed[open_index + 1:-1]


def agy_read_only_rule(rule: str) -> bool:
    """`AgentACPRun.isReadOnlyRule`."""
    action, target = agy_rule_parts(rule)
    if action in ("read_file", "view_file", "list_dir", "list_directory", "grep_search", "find_by_name",
                  "codebase_search", "read"):
        return True
    if action == "mcp":
        return target == "lamp" or target.startswith("lamp/")
    return False


def agy_reader_refusal(data: bytes | None) -> tuple[str, str] | None:
    """`AgentACPRun.readerRefusal` (AgentChatSupport.swift), ported line for line, with the
    setting that decided it: why agy, with these settings, would act without asking Lamp, or
    None when every call it makes still asks. Lamp refuses a reader chat on the same reasons.
    AgentChatSupportTests holds the two to the same answers."""
    def no_constants(name):
        raise ValueError(name)  # JSONSerialization reads no NaN or Infinity
    if data is None:
        return None
    try:
        settings = json.loads(data, parse_constant=no_constants)
    except ValueError:
        return None
    if not isinstance(settings, dict):
        return None
    permission = settings.get("toolPermission")
    if isinstance(permission, str) and permission in ("always-proceed", "proceed-in-sandbox"):
        return AGY_REFUSAL % "act", f"toolPermission: {permission}"
    permissions = settings.get("permissions")
    permissions = permissions if isinstance(permissions, dict) else None
    strings = lambda key: (lambda value: value if isinstance(value, list) and all(isinstance(v, str) for v in value)
                           else [])(permissions.get(key) if permissions is not None else None)
    allowed = strings("allow")
    # An ask or deny rule for the same action, on everything, comes before the allow: such a
    # call still reaches Lamp, or never runs.
    guarded = strings("ask") + strings("deny")
    covered_actions = {agy_rule_parts(rule)[0] for rule in guarded
                       if agy_rule_parts(rule)[1] in ("", "*")}
    # The same rule asked or denied as well, which comes first.
    covered_rules = {swift_trimmed(rule) for rule in guarded}
    for rule in allowed:
        if (not agy_read_only_rule(rule) and agy_rule_parts(rule)[0] not in covered_actions
                and swift_trimmed(rule) not in covered_rules):
            return AGY_REFUSAL % "run commands or change files", f"permissions.allow: {rule}"
    return None


def check_agy(work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    """Starts an ACP session with lamp-mcp attached, which makes agy connect to it. Without
    `calls` it sends no prompt; with it, asks for Lamp's tool and answers agy's requests for
    permission as Lamp does. Before it prompts, it refuses as Lamp refuses a reader chat
    where the reader's own agy settings would let a call go unasked: Lamp would never see
    the call, and the check would pass on a permission nobody answered. Those settings are
    read, never changed."""
    if calls:
        settings = Path.home() / AGY_SETTINGS
        refusal = agy_reader_refusal(settings.read_bytes() if settings.is_file() else None)
        if refusal:
            return Failure(f"not prompted: {refusal[0]} The setting: {refusal[1]}.")
    process = subprocess.Popen(["agy", "acp"], cwd=work, env=child_environment(), text=True, bufsize=1,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    lines: queue.Queue[str] = queue.Queue()
    threading.Thread(target=lambda: [lines.put(l) for l in process.stdout], daemon=True).start()

    asked: list[str] = []

    def write(message: dict) -> None:
        process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        process.stdin.flush()

    def call(request_id: int, method: str, params: dict) -> dict | None:
        write({"id": request_id, "method": method, "params": params})
        deadline = time.time() + TIMEOUT
        while time.time() < deadline:
            try:
                line = lines.get(timeout=0.5)
            except queue.Empty:
                continue
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue  # agy can print a sign-in link on stdout
            if "method" in message and "id" in message:
                # agy asking something of the client while it works on the request.
                if message["method"] == "session/request_permission":
                    answer = permission_answer(message.get("params") or {})
                    tool = (message.get("params") or {}).get("toolCall") or {}
                    asked.append(f'{tool.get("name")} {json.dumps(tool.get("rawInput"))[:120]} → '
                                 f'{answer["outcome"].get("optionId") or answer["outcome"]["outcome"]}')
                    write({"id": message["id"], "result": answer})
                else:
                    write({"id": message["id"], "error": {"code": -32601, "message": "Method not found"}})
                continue
            if message.get("id") == request_id and "method" not in message:
                return message
        return None

    try:
        call(1, "initialize", {"protocolVersion": 1, "clientInfo": {"name": "lamp-mcp-check", "version": "1"},
                               "clientCapabilities": {"fs": {"readTextFile": False, "writeTextFile": False},
                                                      "terminal": False}})
        session = call(2, "session/new", {"cwd": str(work), "mcpServers": [
            {"name": "lamp", "command": str(server), "args": arguments, "env": []}]})
        if session is None:
            return Failure("no answer to session/new")
        if "error" in session:
            return Failure(f'session/new: {session["error"].get("message")} (sign in with `agy` first)')
        if not calls:
            return ""
        session_id = (session.get("result") or {}).get("sessionId")
        # The mode a reader chat runs in: ask before edits and commands. A prompt in any
        # other mode is not the check, so a switch that fails stops it, as it stops a
        # reader chat's turn (NativeAgentChatView).
        mode = call(3, "session/set_mode", {"sessionId": session_id, "modeId": "default"})
        if mode is None:
            return Failure("no answer to session/set_mode")
        if "error" in mode:
            return Failure(f'session/set_mode: {(mode["error"] or {}).get("message")}')
        turn = call(4, "session/prompt", {"sessionId": session_id,
                                          "prompt": [{"type": "text", "text": CALL_PROMPT}]})
        asked_note = ("asked permission for: " + "; ".join(asked)) if asked else "never asked permission"
        if turn is None:
            return Failure(f"no answer to session/prompt; {asked_note}")
        if "error" in turn:
            return Failure(f'session/prompt: {turn["error"].get("message")}; {asked_note}')
        return asked_note
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()


class Failure(str):
    """A check's note that is a failure in itself: the client was never put in the state the
    check needs, whatever its transcript shows."""


CHECKS = {"agy": check_agy, "claude": check_claude, "codex": check_codex, "opencode": check_opencode}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--only", help="comma-separated clients (default: every one found on PATH)")
    prompts = parser.add_mutually_exclusive_group()
    prompts.add_argument("--no-prompt", action="store_true", help="skip clients that need a model call")
    parser.add_argument("--lamp-mcp", type=Path,
                        help=f"helper to test (default: {BUILT_HELPER.relative_to(REPO)} if built, else the installed app's)")
    parser.add_argument("--update", action="store_true", help="record today's openings in the baseline")
    parser.add_argument("--keep", action="store_true", help="keep the transcripts and print where")
    prompts.add_argument("--call", action="store_true",
                        help=f"have each client call {CALLED_TOOL}; a client passes only if the call succeeds")
    options = parser.parse_args()

    helper = options.lamp_mcp or (BUILT_HELPER if BUILT_HELPER.exists() else INSTALLED_HELPER)
    if not helper.exists():
        print(f"No lamp-mcp at {helper}. Build it (swift build --product lamp-mcp) or pass --lamp-mcp.")
        return 1
    built = time.strftime("%Y-%m-%d %H:%M", time.localtime(helper.stat().st_mtime))
    print(f"lamp-mcp: {helper} (built {built})\n")

    wanted = options.only.split(",") if options.only else CLIENTS
    baseline = json.loads(BASELINE.read_text()) if BASELINE.exists() else {}
    root = Path(tempfile.mkdtemp(prefix="lamp-mcp-check-"))
    library = root / "library"
    library.mkdir()
    arguments = ["--library-root", str(library)]
    # lamp-mcp's home: an empty Application Support, so no switch the reader set in Lamp
    # applies, and nothing a tool leaves for Lamp reaches their Lamp.
    home = root / "home"
    (home / "Library" / "Application Support").mkdir(parents=True)

    results: list[Result] = []
    for client in wanted:
        if client not in CHECKS:
            print(f"{client}: unknown client; choose from {', '.join(CLIENTS)}")
            return 1
        if shutil.which(client) is None:
            results.append(Result(client, "", [], skipped="not installed"))
            continue
        if options.no_prompt and client in NEEDS_PROMPT:
            results.append(Result(client, version_of(client), [], skipped="needs a model call (--no-prompt)"))
            continue
        work = root / client
        work.mkdir()
        print(f"Checking {client}…", flush=True)
        note = CHECKS[client](work, recorder(work, helper, home), arguments, options.call)
        results.append(Result(client, version_of(client), exchanges(work), note=note))
        if options.call:
            (work / "fixture.jsonl").write_text(
                "".join(line + "\n" for line in results[-1].fixture_lines(CALLED_TOOL)))
        # OpenCode's background server keeps the servers it started running after
        # the command exits; whatever is left of this check goes with it.
        subprocess.run(["pkill", "-f", str(root)], stdin=subprocess.DEVNULL)

    failed, changed = False, False
    print()
    for result in results:
        if result.skipped:
            print(f"- {result.client}: skipped, {result.skipped}")
            continue
        opening = result.opening()
        tools = result.best().tool_count() if result.best() else None
        missing = result.unanswered()
        known = baseline.get(result.client)
        # A request left unanswered is the failure that hides, even when the
        # client fell back and got the tools in the end.
        called = result.call_outcome(CALLED_TOOL) if options.call else "ok"
        broken = isinstance(result.note, Failure)
        status = "ok" if tools and not missing and called == "ok" and not broken else "FAIL"
        failed |= not tools or bool(missing) or called != "ok" or broken
        print(f"- {result.client} {result.version}: {status}")
        print(f"    opened with {' → '.join(opening.get('methods') or ['nothing'])}, "
              f"offering MCP {', '.join(opening.get('protocolVersions') or ['?'])}")
        print(f"    {'given ' + str(tools) + ' tools' if tools else 'never given the tools'}")
        if options.call:
            print(f"    called {CALLED_TOOL}: {called}")
        if missing:
            print(f"    UNANSWERED: {', '.join(missing)}")
        if result.note:
            print(f"    {result.note.strip()}")
        if known is not None and known != opening and opening:
            changed = True
            print(f"    CHANGED since the baseline, which has {' → '.join(known.get('methods', []))} "
                  f"offering {', '.join(known.get('protocolVersions', []))}")
        if options.update and opening:
            baseline[result.client] = opening

    if options.update:
        BASELINE.write_text(json.dumps(baseline, indent=2, sort_keys=True) + "\n")
        print(f"\nRecorded the openings in {BASELINE.relative_to(REPO)}.")
    elif changed:
        print("\nAn opening changed. Add its messages from the transcript to LampMCPClientReplayTests "
              "as a verbatim fixture, then run again with --update.")
    if options.keep or failed or changed:
        print(f"\nTranscripts: {root}")
        if options.call:
            print(f"Each client's lines through its call, verbatim: {root}/<client>/fixture.jsonl")
    else:
        shutil.rmtree(root, ignore_errors=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
