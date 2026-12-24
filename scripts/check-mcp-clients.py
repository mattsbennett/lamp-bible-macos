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

A CLI passes only when all six of these were seen (Result.observations), each read from the
recorders' logs after the check and its cleanup are over; one not seen is a failure:

1. lamp-mcp started, and the end of every lamp-mcp process is recorded: exit 0 after its
   input closed or its recorder was signalled, or death by HUP, INT or TERM that its
   recorder received and passed on, or by KILL or PIPE.
2. Every line lamp-mcp wrote is the one reply to a request sent to that process.
3. Every request has a reply, and a reply to a method lamp-mcp serves is a result object.
4. tools/list gave at least one tool.
5. With --call, `list_modules` was called, and every reply is complete, not an error, and
   made only of text blocks.
6. The client got as far as Lamp itself requires: a CLI exits 0 in time; agy passes the
   conditions Lamp fails a turn on (`runACPSynchronously`), asks permission to call Lamp's
   tool, so Lamp's permission path is exercised, offers allow-once for it, and ends its
   turn with `end_turn`. agy's own exit is printed, not judged, since
   Lamp doesn't judge it.

A pass does not mean that the client accepted the result, that agy exited cleanly, or that
OpenCode can call Lamp's tool: its runs so far hit its free-usage limit before calling.

With --call, every CLI sends a prompt: Antigravity over ACP, with Lamp's answer to its
permission request, in either of the shapes it asks in (`mcp_lamp_list_modules`, or from
1.6.1 `call_mcp_tool` naming the server and the tool); OpenCode through `opencode run`, as
Lamp's reader chats start it.
Each CLI's own lines, from its first up to that call, are written beside its transcript as
`fixture.jsonl`, verbatim, for the replay tests.

    scripts/check-mcp-clients.py                 # every CLI found on PATH
    scripts/check-mcp-clients.py --only agy,codex
    scripts/check-mcp-clients.py --no-prompt     # only those that open without a model call
    scripts/check-mcp-clients.py --call --keep   # each calls list_modules; keep the lines
    scripts/check-mcp-clients.py --call --only opencode --opencode-model opencode/big-pickle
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
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from collections import Counter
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
# What lamp-mcp serves: a reply to any of these must be a result object.
SERVED_METHODS = {"initialize", "server/discover", "ping", "tools/list", "tools/call", "prompts/list",
                  "prompts/get"}
CLIENTS = ["agy", "claude", "codex", "opencode"]
# Set from --opencode-model: the model `opencode run` calls with, as Lamp passes the one
# the reader chose (AgentChatSupport's `--model`).
OPENCODE_MODEL: str | None = None
NEEDS_PROMPT = {"claude", "codex"}
TIMEOUT = 180
# How long, after its client's check and the cleanup, each recorder has to write its end.
END_BOUND = 15


class Failure(str):
    """A check's note that is a failure in itself: the client never got as far as Lamp
    requires, whatever its transcript shows."""


class Reached(str):
    """A check's note when the client got as far as Lamp itself requires (observation 6).
    Only this passes it: a plain string, a Failure or nothing does not."""


def noted(note: str, extra: str) -> str:
    """`note` with `extra` added, of the same kind."""
    return type(note)(f"{note}; {extra}" if note else extra)


def parse(text: str):
    """JSON as a client must read it: NaN, Infinity and -Infinity are not JSON."""
    def refuse(constant):
        raise ValueError(f"{constant} is not JSON")
    return json.loads(text, parse_constant=refuse)


def transcript_lines(path: Path) -> list[str]:
    """A transcript's lines, split where its writer ended them: at newline bytes only, never
    at the other separators `splitlines` takes (U+2028, form feed and the like), which a JSON
    string may hold. Each is read as UTF-8; a byte that isn't is kept as a lone surrogate
    (`surrogateescape`), which `not_utf8` finds."""
    if not path.exists():
        return []
    lines = path.read_bytes().split(b"\n")
    lines = lines[:-1] if lines and lines[-1] == b"" else lines
    return [line.decode("utf-8", "surrogateescape") for line in lines]


def not_utf8(line: str) -> bool:
    """Whether a transcript line held bytes that are not UTF-8 (`transcript_lines`)."""
    try:
        line.encode("utf-8")
        return False
    except UnicodeEncodeError:
        return True


def line_key(value) -> str:
    """A JSON-RPC id as a key: 1 and "1" are different ids."""
    return json.dumps(value, sort_keys=True)


@dataclass
class Exchange:
    """One lamp-mcp process, as its recorder kept it: every line the client sent, every line
    lamp-mcp wrote, and how lamp-mcp ended."""

    sent: list = field(default_factory=list)
    # What the client wrote, line for line as it wrote it, for verbatim fixtures.
    sent_lines: list[str] = field(default_factory=list)
    # What lamp-mcp wrote, line for line.
    received_lines: list[str] = field(default_factory=list)
    # The recorder's end record (`record`), or None if it wrote none.
    end: dict | None = None

    def requests(self) -> list[dict]:
        """What the client asked: every message it sent with a method and an id."""
        return [m for m in self.sent if isinstance(m, dict) and isinstance(m.get("method"), str) and "id" in m]

    def replies(self) -> dict[str, list[dict]]:
        """Every reply lamp-mcp wrote, by its id, in order. Only well-formed replies are here;
        observation 2 says what else it wrote."""
        found: dict[str, list[dict]] = {}
        for line in self.received_lines:
            try:
                message = parse(line)
            except ValueError:
                continue
            if isinstance(message, dict) and "method" not in message and "id" in message:
                found.setdefault(line_key(message["id"]), []).append(message)
        return found

    def reply(self, request_id) -> dict | None:
        """The first reply to `request_id`, for what the check prints and keeps."""
        return next(iter(self.replies_to(request_id)), None)

    def replies_to(self, request_id) -> list[dict]:
        return self.replies().get(line_key(request_id), [])

    def tool_count(self) -> int | None:
        for request in self.requests():
            if request["method"] == "tools/list":
                result = (self.reply(request["id"]) or {}).get("result")
                if isinstance(result, dict) and isinstance(result.get("tools"), list):
                    return len(result["tools"])
        return None

    def call(self, tool: str) -> tuple[int, str] | None:
        """Where the client first called `tool` and lamp-mcp's answer passed (its index among
        the lines sent), or the first call and why it did not; None if never called."""
        first = None
        for index, message in enumerate(self.sent):
            if not (isinstance(message, dict) and message.get("method") == "tools/call" and "id" in message
                    and isinstance(message.get("params"), dict) and message["params"].get("name") == tool):
                continue
            problem = call_problem(self.reply(message["id"]))
            if problem is None:
                return index, "ok"
            first = first or (index, problem)
        return first

    # The six observations: each returns None when it was seen, else why not.

    def ended_by_its_client(self) -> str | None:
        """1. lamp-mcp's end is recorded, and it is an end its client gave it: exit 0 once its
        input closed or its recorder was signalled; death by a signal the recorder received
        and passed on (HUP, INT, TERM); or by KILL or PIPE, which no recorder can pass on."""
        end = self.end
        if end is None:
            return "lamp-mcp's end was not recorded"
        if end["outputComplete"] is not True:
            return "lamp-mcp's output was still open when its recorder gave up waiting for it"
        if end["exit"] == 0:
            return None if end["inputEnded"] or end["signalsForwarded"] else \
                "lamp-mcp exited 0 while its input was open and no signal had reached it"
        if end["exit"] is not None:
            return f"lamp-mcp exited {end['exit']}"
        number = end["signal"]
        name = signal.Signals(number).name if number in signal.valid_signals() else str(number)
        if number in (signal.SIGKILL, signal.SIGPIPE):
            return None
        if number in FORWARDED_SIGNALS and name in end["signalsForwarded"]:
            return None
        return f"lamp-mcp died by {name}, which its recorder did not pass on"

    def only_replies(self) -> str | None:
        """2. Every line lamp-mcp wrote is the one reply to a request sent to this process."""
        asked = Counter(line_key(r["id"]) for r in self.requests())
        seen: Counter[str] = Counter()
        for line in self.received_lines:
            if not_utf8(line) or "\r" in line:
                return f"lamp-mcp wrote a line that is not UTF-8 ended by a newline alone: {line[:120]!r}"
            try:
                message = parse(line)
            except ValueError:
                return f"lamp-mcp wrote a line that is not JSON: {line[:120]}"
            error = message.get("error") if isinstance(message, dict) else None
            if not (isinstance(message, dict) and message.get("jsonrpc") == "2.0" and "method" not in message
                    and "id" in message and ("result" in message) != ("error" in message)
                    and ("error" not in message or (isinstance(error, dict) and type(error.get("code")) is int
                                                    and isinstance(error.get("message"), str)))):
                return f"lamp-mcp wrote something that is not a reply: {line[:120]}"
            key = line_key(message["id"])
            if key not in asked:
                return f"lamp-mcp replied to id {key}, which was never asked"
            seen[key] += 1
            if seen[key] > asked[key]:
                return f"lamp-mcp replied to id {key} more often than it was asked"
        return None

    def all_answered(self) -> str | None:
        """3. Every request has a reply, and a reply to a method lamp-mcp serves is a result
        object. Methods it doesn't serve, which clients probe (`resources/list`), may be
        answered with an error."""
        asked = Counter(line_key(r["id"]) for r in self.requests())
        for request in self.requests():
            replies = self.replies_to(request["id"])
            if len(replies) < asked[line_key(request["id"])]:
                return f'UNANSWERED: {request["method"]} (id {line_key(request["id"])})'
            for reply in replies if request["method"] in SERVED_METHODS else []:
                if not isinstance(reply.get("result"), dict):
                    said_ = said(reply["error"]) if "error" in reply else "no result object"
                    return f'lamp-mcp answered {request["method"]} (id {line_key(request["id"])}): {said_}'
        return None


def call_problem(reply) -> str | None:
    """5, for one call of `list_modules`: why lamp-mcp's reply is not a finished result
    that is not an error and is made only of text, or None when it is."""
    if reply is None:
        return "unanswered"
    if "error" in reply:
        return f"error {said(reply['error'])}"
    result = reply.get("result")
    if not isinstance(result, dict):
        return "no result object"
    if result.get("resultType", "complete") != "complete" or "task" in result:
        return f"an unfinished result ({json.dumps(result.get('resultType', 'task'))[:40]})"
    if result.get("isError", False) is not False:
        text = " ".join(b["text"] for b in result.get("content") or []
                        if isinstance(b, dict) and isinstance(b.get("text"), str))
        return f"isError: {text[:200]}"
    content = result.get("content")
    if not (isinstance(content, list) and content
            and all(isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str)
                    for b in content)):
        return "its content is not text blocks only"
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
            method = message.get("method") if isinstance(message, dict) else None
            if not isinstance(method, str) or method.startswith("notifications/"):
                continue
            if method == "tools/list":
                break
            methods.append(method)
            params = message.get("params") if isinstance(message.get("params"), dict) else {}
            meta = params.get("_meta") if isinstance(params.get("_meta"), dict) else {}
            version = params.get("protocolVersion") or meta.get("io.modelcontextprotocol/protocolVersion")
            if version and version not in offered:
                offered.append(version)
        return {"methods": methods, "protocolVersions": offered}

    def observations(self, calls: bool) -> dict[int, str | None]:
        """The six things a pass means, each None when it was seen and otherwise why not.
        Each starts unseen: what the check never saw is not a pass."""
        found: dict[int, str | None] = {}
        processes = self.exchanges
        found[1] = "lamp-mcp was never started" if not processes else next(
            (problem for problem in (e.ended_by_its_client() for e in processes) if problem), None)
        found[2] = "lamp-mcp was never started" if not processes else next(
            (problem for problem in (e.only_replies() for e in processes) if problem), None)
        found[3] = "lamp-mcp was never started" if not processes else next(
            (problem for problem in (e.all_answered() for e in processes) if problem), None)
        # 4. tools/list gave at least one tool, every time it was asked.
        def listed(reply: dict) -> int:
            result = reply.get("result")
            tools = result.get("tools") if isinstance(result, dict) else None
            return sum(isinstance(t, dict) and isinstance(t.get("name"), str) and t["name"] != "" for t in tools) \
                if isinstance(tools, list) else 0
        listings = [listed(reply) for e in processes for r in e.requests() if r["method"] == "tools/list"
                    for reply in e.replies_to(r["id"])]
        found[4] = None if listings and all(listings) else \
            ("never given the tools" if not any(listings) else "a tools/list gave no tools")
        # 5. With --call: list_modules was called, and every reply passes.
        if calls:
            answers = [call_problem(reply) for e in processes for r in e.requests()
                       if r["method"] == "tools/call" and isinstance(r.get("params"), dict)
                       and r["params"].get("name") == CALLED_TOOL
                       for reply in e.replies_to(r["id"]) or [None]]
            found[5] = f"{CALLED_TOOL} was never called" if not answers else next(
                (f"called {CALLED_TOOL}: {problem}" for problem in answers if problem), None)
        else:
            found[5] = None
        # 6. The client got as far as Lamp itself requires.
        found[6] = None if isinstance(self.note, Reached) else (
            str(self.note).strip() or "the check never said the client got that far")
        return found

    def verdict(self, calls: bool) -> list[str]:
        """Every observation not seen, as the reason it was not; empty only when all six were.
        The one place the check decides."""
        if self.skipped:
            return []
        return [f"{number}. {problem}" for number, problem in self.observations(calls).items() if problem]

    def fixture_lines(self, tool: str) -> list[str]:
        """The client's own lines, verbatim, from its first through its call of `tool`
        (or through everything it sent, when it never called it)."""
        for exchange in self.exchanges:
            found = exchange.call(tool)
            if found is not None and found[1] == "ok":
                return exchange.sent_lines[:found[0] + 1]
        exchange = self.best()
        return exchange.sent_lines if exchange else []


def read_lines(path: Path) -> list[tuple[str, dict]]:
    """Each JSON line with the text it was read from."""
    lines = []
    for line in transcript_lines(path):
        try:
            lines.append((line, parse(line)))
        except ValueError:
            pass
    return lines


def recorder(directory: Path, helper: Path, home: Path) -> Path:
    """A stand-in for lamp-mcp that keeps both directions, one pair of files per process,
    and runs lamp-mcp in `home` rather than the reader's: Foundation takes the user's
    Library, and so Application Support, from CFFIXED_USER_HOME. The shim `exec`s this
    script's `--record` mode, so the process a client starts, and signals, is the recorder."""
    script = directory / "lamp-mcp-recorder"
    script.write_text(
        "#!/bin/sh\n"
        f"exec {shlex.quote(sys.executable)} -I -B {shlex.quote(str(Path(__file__).resolve()))} --record "
        f'{shlex.quote(str(directory))} {shlex.quote(str(helper))} {shlex.quote(str(home))} -- "$@"\n'
    )
    script.chmod(0o755)
    return script


# The signals a client may end its server with, which the recorder passes on to lamp-mcp.
FORWARDED_SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)


def record(arguments: list[str]) -> int:
    """`--record DIR HELPER HOME -- ARGS…`: runs lamp-mcp as this process's child, passing
    bytes between it and the client unbuffered and unchanged both ways, and keeping each
    direction in DIR (`sent.<pid>.jsonl`, `received.<pid>.jsonl`, `stderr.<pid>.log`).

    When lamp-mcp exits, and what it wrote is passed on and recorded, it writes
    `end.<pid>.json`: its exit status or the signal it died by, whether the client had closed
    its input by then, the signals this process received and passed on while lamp-mcp ran,
    and whether lamp-mcp's output ended within 5 seconds of its exit (`outputComplete`).
    Then it closes its output, so a client sees a server that died
    close rather than hang, and exits with lamp-mcp's status, whether or not the client
    still holds its input open."""
    directory, helper, home = Path(arguments[0]), arguments[1], arguments[2]
    passed = arguments[4:] if len(arguments) > 3 and arguments[3] == "--" else arguments[3:]
    pid = os.getpid()
    environment = {**os.environ, "CFFIXED_USER_HOME": home, "HOME": home}
    with open(directory / f"stderr.{pid}.log", "ab") as errors:
        child = subprocess.Popen([helper, *passed], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=errors, env=environment, bufsize=0)
    forwarded: list[str] = []

    def forward(number, _frame) -> None:
        # `poll` reaps lamp-mcp if it has ended; one that has can't be ended by this signal.
        if child.poll() is not None:
            return
        forwarded.append(signal.Signals(number).name)
        try:
            child.send_signal(number)
        except OSError:
            pass  # it has already gone

    for number in FORWARDED_SIGNALS:
        signal.signal(number, forward)
    input_ended = threading.Event()

    def write_all(descriptor: int, data: bytes) -> None:
        view = memoryview(data)
        while view:
            view = view[os.write(descriptor, view):]

    def client_to_lamp() -> None:
        with open(directory / f"sent.{pid}.jsonl", "ab", buffering=0) as log:
            while True:
                data = os.read(0, 65536)
                if not data:
                    input_ended.set()
                    break
                log.write(data)
                try:
                    write_all(child.stdin.fileno(), data)
                except OSError:
                    break  # lamp-mcp has gone; the end is its to record
        try:
            child.stdin.close()
        except OSError:
            pass

    def lamp_to_client() -> None:
        delivering = True
        with open(directory / f"received.{pid}.jsonl", "ab", buffering=0) as log:
            while True:
                data = os.read(child.stdout.fileno(), 65536)
                if not data:
                    break
                log.write(data)
                if delivering:
                    try:
                        write_all(1, data)
                    except OSError:
                        # The client closed its end: nothing more reaches it, but everything
                        # lamp-mcp writes is still recorded.
                        delivering = False

    threading.Thread(target=client_to_lamp, daemon=True).start()
    output = threading.Thread(target=lamp_to_client, daemon=True)
    output.start()
    status = child.wait()
    # Whether the client had closed lamp-mcp's input when it exited, not after.
    input_had_ended = input_ended.is_set()
    # What lamp-mcp wrote before it exited is still in the pipe: pass it on and record it,
    # then write the end, saying whether all of it was, then close.
    output.join(timeout=5)
    end = {"exit": status if status >= 0 else None, "signal": -status if status < 0 else None,
           "inputEnded": input_had_ended, "signalsForwarded": forwarded,
           "outputComplete": not output.is_alive()}
    written = directory / f"end.{pid}.json.partial"
    written.write_text(json.dumps(end))
    written.rename(directory / f"end.{pid}.json")
    os.close(1)
    os._exit(status if status >= 0 else 128 - status)


def exchanges(directory: Path) -> list[Exchange]:
    """Every lamp-mcp process the recorders in `directory` started, each found by the
    stderr log its recorder opens before it starts lamp-mcp."""
    found = []
    for errors in sorted(directory.glob("stderr.*.log")):
        pid = errors.name.split(".")[1]
        lines = read_lines(directory / f"sent.{pid}.jsonl")
        received = directory / f"received.{pid}.jsonl"
        found.append(Exchange(
            [m for _, m in lines], [l for l, _ in lines],
            transcript_lines(received),
            read_end(directory / f"end.{pid}.json")))
    return found


def wait_for_ends(directory: Path, bound: float = END_BOUND) -> None:
    """Waits, up to `bound` seconds, until every recorder in `directory` has written its
    end. One that hasn't by then is judged as it stands: observation 1 fails."""
    deadline = time.monotonic() + bound
    while time.monotonic() < deadline:
        pids = [errors.name.split(".")[1] for errors in directory.glob("stderr.*.log")]
        if all((directory / f"end.{pid}.json").exists() for pid in pids):
            return
        time.sleep(0.1)


def read_end(path: Path) -> dict | None:
    """The end the recorder wrote for one lamp-mcp process, or None if it wrote none, or
    one that isn't the recorder's."""
    try:
        end = parse(path.read_text())
    except (OSError, ValueError):
        return None
    if not isinstance(end, dict):
        return None
    exit_, signal_ = end.get("exit"), end.get("signal")
    shaped = ((isinstance(exit_, int) and signal_ is None) or (exit_ is None and isinstance(signal_, int))) \
        and isinstance(end.get("inputEnded"), bool) and isinstance(end.get("signalsForwarded"), list) \
        and isinstance(end.get("outputComplete"), bool)
    return end if shaped else None


def child_environment() -> dict:
    # A CLI started from a Claude Code shell otherwise runs as that session's child.
    return {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}


def run(command: list[str], cwd: Path, input: str | None = None) -> str:
    """Runs a client to the end: Reached when it exited 0, else a Failure saying how it ended,
    whatever its transcript shows: a client that crashed after its call was recorded did
    not finish the check."""
    try:
        done = subprocess.run(command, cwd=cwd, env=child_environment(),
                              stdin=subprocess.DEVNULL if input is None else None, input=input,
                              capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return Failure(f"{command[0]} timed out after {TIMEOUT}s")
    except OSError as error:
        return Failure(f"{command[0]} could not be started: {error}")
    if done.returncode != 0:
        return Failure(f"{command[0]} exited {done.returncode}: {(done.stdout + done.stderr)[-600:]}")
    return Reached("")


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
    return run(command, work)


def check_codex(work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    quoted = lambda value: json.dumps(value)
    # Approved as Lamp's own configuration approves them (AgentMCPConfigurationSupport).
    approval = ',default_tools_approval_mode="approve"' if calls else ""
    table = (f"mcp_servers={{lamp={{command={quoted(str(server))},"
             f"args=[{', '.join(quoted(a) for a in arguments)}],required=true{approval}}}}}")
    return run(["codex", "exec", "--skip-git-repo-check", "-s", "read-only", "-c", table,
                CALL_PROMPT if calls else PROMPT], work)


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
    note = run(["opencode", "mcp", "list"], work)
    deadline = time.time() + 30
    while time.time() < deadline and not any(e.tool_count() is not None for e in exchanges(work)):
        time.sleep(0.5)
    return note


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
    # A model of the reader's plan where one is named: without it OpenCode takes its free
    # default, whose limit can be spent while the reader's own provider still answers.
    model = ["--model", OPENCODE_MODEL] if OPENCODE_MODEL else []
    return run(["opencode", "run", "--format", "json", "--agent", "lamp-check", *model], work, input=CALL_PROMPT)


def said(error) -> str:
    """What a JSON-RPC error says, whatever shape it came in."""
    return str(error.get("message")) if isinstance(error, dict) else json.dumps(error)[:200]


def asks_for_lamps_tool(params: dict) -> bool:
    """Whether agy's permission request is for Lamp's `list_modules`, in either shape agy
    asks in, as `AgentACPRun.isLampTool` and `mcpCall` read it (AgentChatSupport.swift
    2555-2576), but for this one tool."""
    call = params.get("toolCall")
    if not isinstance(call, dict):
        return False
    name, given = call.get("name"), call.get("rawInput")
    if (name == "call_mcp_tool" and isinstance(given, dict)
            and isinstance(given.get("ServerName"), str) and given["ServerName"]
            and isinstance(given.get("ToolName"), str) and given["ToolName"]):
        # From agy 1.6.1: one generic tool, naming the server and the tool in its input.
        # Its `args`, when an object, must name the same.
        args = call.get("args")
        if isinstance(args, dict) and (args.get("ServerName") != given["ServerName"]
                                       or args.get("ToolName") != given["ToolName"]):
            return False
        return given["ServerName"] == "lamp" and given["ToolName"] == CALLED_TOOL
    return name == f"mcp_lamp_{CALLED_TOOL}"


def permission_answer(params: dict) -> tuple[dict, bool]:
    """Lamp's answer to agy's `session/request_permission` in a reader chat, and whether it
    allows the call: `AgentACPRun.decide` (AgentChatSupport.swift 2596-2632), but allowing
    only Lamp's `list_modules`, as Claude is allowed only that tool here.

    - `options` must be a list of objects, or nothing is chosen (2600);
    - an option's id is the first of that kind's `optionId`, and only a string (2601-2603);
    - the refusal is `reject_once`, else `reject_always` (2604);
    - with no `toolCall` object, or one whose `toolCallId` begins `interaction_`, the call
      is refused (2605-2606);
    - Lamp's tool is allowed once, if it can be (2631)."""
    options = params.get("options")
    if not (isinstance(options, list) and all(isinstance(o, dict) for o in options)):
        return {"outcome": {"outcome": "cancelled"}}, False

    def option(kind: str) -> str | None:
        found = next((o for o in options if o.get("kind") == kind), None)
        chosen = found.get("optionId") if found is not None else None
        return chosen if isinstance(chosen, str) else None

    reject = option("reject_once")
    reject = reject if reject is not None else option("reject_always")
    call = params.get("toolCall")
    refused = (not isinstance(call, dict)
               or (isinstance(call.get("toolCallId"), str) and call["toolCallId"].startswith("interaction_")))
    allowed = not refused and asks_for_lamps_tool(params) and option("allow_once") is not None
    chosen = option("allow_once") if allowed else reject
    if chosen is None:
        return {"outcome": {"outcome": "cancelled"}}, False
    return {"outcome": {"outcome": "selected", "optionId": chosen}}, allowed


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
    read, never changed.

    It never raises: whatever agy does, or doesn't, comes back as a Failure. Everything agy
    wrote is kept beside the transcript as `acp.jsonl`. agy's own exit is a note, not a
    failure: Lamp doesn't judge it either (`runACPSynchronously`)."""
    if calls:
        settings = Path.home() / AGY_SETTINGS
        refusal = agy_reader_refusal(settings.read_bytes() if settings.is_file() else None)
        if refusal:
            return Failure(f"not prompted: {refusal[0]} The setting: {refusal[1]}.")
    try:
        process = subprocess.Popen(["agy", "acp"], cwd=work, env=child_environment(),
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except OSError as error:
        return Failure(f"agy could not be started: {error}")
    try:
        note = drive_agy(process, work, server, arguments, calls)
    finally:
        try:
            process.stdin.close()
        except (OSError, ValueError):
            pass  # agy had already gone
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    return noted(note, f"agy exited {process.returncode}")


def drive_agy(process: subprocess.Popen, work: Path, server: Path, arguments: list[str], calls: bool) -> str:
    """One ACP session with `process`, as `check_agy` describes: Reached, or a Failure."""
    lines: queue.Queue[str | None] = queue.Queue()
    transcript = work / "acp.jsonl"

    def read() -> None:
        # As Lamp reads agy (AgentChatLineReader, AgentChatSupport.swift 1257-1273): split
        # at newline bytes, each line trimmed and read as UTF-8 with replacement. Only a line
        # agy ended counts: an unended last one is printed but never read (NativeAgentChatView
        # .swift 776 and 941).
        with transcript.open("ab") as kept:
            for raw in process.stdout:
                kept.write(raw)
                kept.flush()
                if raw.endswith(b"\n"):
                    text = raw[:-1].decode("utf-8", "replace").strip()
                    if text:
                        lines.put(text)
        lines.put(None)  # agy's output ended: nothing it was asked will be answered

    threading.Thread(target=read, daemon=True).start()
    ended = False

    def gone() -> str:
        return ": agy ended" if ended else f" in {TIMEOUT}s"

    asked: list[str] = []
    # Requests for Lamp's own tool that Lamp would not allow: agy offered no "allow once",
    # or asked it as a question (`interaction_`).
    unallowed: list[str] = []
    # Requests for Lamp's own tool, allowed or not.
    lamps: list[str] = []

    def write(message: dict) -> None:
        """Sends one message, and never raises, as Lamp's `sendDecided` doesn't: an agy that
        has gone simply answers nothing more."""
        nonlocal ended
        try:
            process.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode())
            process.stdin.flush()
        except (OSError, ValueError):
            ended = True

    def call(request_id: int, method: str, params: dict):
        """agy's reply to a request, or None when none came: it timed out, or agy ended."""
        nonlocal ended
        if ended:
            return None
        write({"id": request_id, "method": method, "params": params})
        deadline = time.monotonic() + TIMEOUT
        while not ended and time.monotonic() < deadline:
            try:
                line = lines.get(timeout=0.5)
            except queue.Empty:
                continue
            if line is None:
                ended = True
                break
            try:
                message = parse(line)  # as JSONSerialization reads it: no NaN
            except ValueError:
                continue  # agy can print a sign-in link on stdout
            if not isinstance(message, dict):
                continue  # not a message at all, such as a bare number
            if isinstance(message.get("method"), str) and "id" in message:
                # agy asking something of the client while it works on the request.
                params_ = message.get("params")
                # A request whose params aren't an object is one Lamp doesn't serve
                # (NativeAgentChatView.swift 852).
                if message["method"] == "session/request_permission" and isinstance(params_, dict):
                    answer, allowed = permission_answer(params_)
                    tool = params_.get("toolCall") if isinstance(params_.get("toolCall"), dict) else {}
                    if asks_for_lamps_tool(params_):
                        lamps.append(str(tool.get("name")))
                        if not allowed:
                            unallowed.append(str(tool.get("name")))
                    asked.append(f'{tool.get("name")} {json.dumps(tool.get("rawInput"))[:120]} → '
                                 f'{answer["outcome"].get("optionId") or answer["outcome"]["outcome"]}')
                    write({"id": message["id"], "result": answer})
                else:
                    write({"id": message["id"], "error": {"code": -32601, "message": "Method not found"}})
                continue
            if message.get("id") == request_id and "method" not in message:
                return message
        return None

    def gate(reply, method: str, session: bool = False):
        """The one test of every reply agy gives: its result object, or a Failure. Where a
        session is expected, its `sessionId` must be a string, as Lamp requires."""
        if reply is None:
            return Failure(f"no answer to {method}{gone()}")
        if "error" in reply:
            return Failure(f"{method}: {said(reply['error'])}" + (" (sign in with `agy` first)" if session else ""))
        result = reply.get("result")
        if not isinstance(result, dict):
            return Failure(f"{method}: no result object")
        if session and not isinstance(result.get("sessionId"), str):
            return Failure(f"{method}: no sessionId")
        return result

    opened = gate(call(1, "initialize", {
        "protocolVersion": 1, "clientInfo": {"name": "lamp-mcp-check", "version": "1"},
        "clientCapabilities": {"fs": {"readTextFile": False, "writeTextFile": False}, "terminal": False}}),
        "initialize")
    if isinstance(opened, Failure):
        return opened
    session = gate(call(2, "session/new", {"cwd": str(work), "mcpServers": [
        {"name": "lamp", "command": str(server), "args": arguments, "env": []}]}), "session/new", session=True)
    if isinstance(session, Failure):
        return session
    if not calls:
        return Reached("")
    session_id = session["sessionId"]
    # The mode a reader chat runs in: ask before edits and commands. A prompt in any other
    # mode is not the check, so a switch that fails stops it, as it stops a reader chat's
    # turn (NativeAgentChatView).
    mode = gate(call(3, "session/set_mode", {"sessionId": session_id, "modeId": "default"}), "session/set_mode")
    if isinstance(mode, Failure):
        return mode
    turn = gate(call(4, "session/prompt", {"sessionId": session_id,
                                          "prompt": [{"type": "text", "text": CALL_PROMPT}]}), "session/prompt")
    asked_note = ("asked permission for: " + "; ".join(asked)) if asked else "never asked permission"
    if isinstance(turn, Failure):
        return noted(turn, asked_note)
    if unallowed:
        return Failure(f"agy asked to call Lamp's tool in a way Lamp wouldn't allow once; {asked_note}")
    if not lamps:
        return Failure("agy never asked permission to call Lamp's tool, so Lamp's permission path "
                       f"wasn't exercised; {asked_note}")
    # The turn must end as asked: one that ran out, was refused or cancelled did not finish
    # the check, whatever was recorded before it stopped.
    if turn.get("stopReason") != "end_turn":
        return Failure(f"session/prompt ended {json.dumps(turn.get('stopReason'))}, not end_turn; {asked_note}")
    return Reached(asked_note)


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
    parser.add_argument("--opencode-model",
                        help="model for OpenCode's --call run, e.g. opencode/big-pickle "
                             "(default: OpenCode's own, which may be a free one with a limit)")
    options = parser.parse_args()
    if options.opencode_model and not options.call:
        parser.error("--opencode-model needs --call: only the call runs a model")
    global OPENCODE_MODEL
    OPENCODE_MODEL = options.opencode_model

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
        try:
            note = CHECKS[client](work, recorder(work, helper, home), arguments, options.call)
        except Exception as error:  # a check that broke is that client's failure, never the run's
            note = Failure(f"the check itself failed: {type(error).__name__}: {error}")
        # OpenCode's background server keeps the servers it started running after the
        # command exits. Its recorders are ended as a client ends one, so each passes the
        # signal on and writes lamp-mcp's end; only then is the check judged.
        subprocess.run(["pkill", "-TERM", "-f", "--", f"--record {work}"], stdin=subprocess.DEVNULL)
        wait_for_ends(work)
        results.append(Result(client, version_of(client), exchanges(work), note=note))
        if options.call:
            (work / "fixture.jsonl").write_text(
                "".join(line + "\n" for line in results[-1].fixture_lines(CALLED_TOOL)), errors="surrogateescape")
        # Whatever is left of this check goes now, after it was judged, and a recorder
        # whose lamp-mcp ignored the signal goes with it.
        subprocess.run(["pkill", "-f", str(root)], stdin=subprocess.DEVNULL)
        subprocess.run(["pkill", "-KILL", "-f", "--", f"--record {work}"], stdin=subprocess.DEVNULL)

    failed, changed = False, False
    print()
    for result in results:
        if result.skipped:
            print(f"- {result.client}: skipped, {result.skipped}")
            continue
        opening = result.opening()
        tools = result.best().tool_count() if result.best() else None
        known = baseline.get(result.client)
        reasons = result.verdict(options.call)
        failed |= bool(reasons)
        print(f"- {result.client} {result.version}: {'FAIL' if reasons else 'ok'}")
        print(f"    opened with {' → '.join(opening.get('methods') or ['nothing'])}, "
              f"offering MCP {', '.join(opening.get('protocolVersions') or ['?'])}")
        if tools:
            print(f"    given {tools} tools")
        if options.call and not reasons:
            print(f"    called {CALLED_TOOL}: ok")
        for reason in reasons:
            print(f"    {reason}")
        if result.note and not isinstance(result.note, Failure):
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
    # Hidden: the recorder each client starts in place of lamp-mcp (`recorder`).
    if sys.argv[1:2] == ["--record"]:
        sys.exit(record(sys.argv[2:]))
    sys.exit(main())
