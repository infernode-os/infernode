#!/usr/bin/env python3
# claude-gate — OpenAI-compatible /v1 gateway over the Claude Agent SDK.
#
# Purpose: let InferNode's llmsrv (`-b openai -u http://127.0.0.1:11435/v1`)
# reach Anthropic models through the locally-authenticated Claude Code CLI
# (subscription / Agent-SDK-credit billing) instead of a raw API key.
#
# The hard part this daemon solves is the tool-calling inversion: llmsrv
# expects a Messages-shaped backend that RETURNS tool calls to the caller
# (nerva runs its own tool loop, with its own policy enforcement), while the
# Agent SDK wants to run the loop itself.  Bridge: every tool def in the
# request is registered as an in-process SDK MCP tool whose handler parks on
# a future ("hanging handler").  When Claude calls it, the pending HTTP
# request is answered with an OpenAI `tool_calls` response and the SDK query
# stays alive, blocked inside the handler.  The next HTTP request carries
# the tool results (role=tool messages); they resolve the futures and the
# query continues to the final text.
#
# Endpoints (bind 127.0.0.1 only — no auth of its own):
#   POST /v1/chat/completions    (non-streaming + single-chunk SSE)
#   GET  /v1/models
#   GET  /health
#
# Config (env):
#   CLAUDE_GATE_HOST          default 127.0.0.1
#   CLAUDE_GATE_ALLOW_REMOTE "1" = serve a non-loopback CLAUDE_GATE_HOST anyway
#                            (refused otherwise: the gate has no auth)
#   CLAUDE_GATE_PORT          default 11435
#   CLAUDE_GATE_MOCK          "1" = deterministic mock backend (tests; no CLI)
#   CLAUDE_GATE_HOLD_TIMEOUT  seconds a turn may sit waiting for tool results
#                             before it is reaped (default 1800 — nerva's
#                             human-on-the-loop authorization can be slow)
#   CLAUDE_GATE_MODEL         default model when the request names none
#   CLAUDE_GATE_MODELS        comma-separated list advertised on /v1/models
#                             (sonnet,opus,haiku)
#   CLAUDE_GATE_SESSIONS      "0" = replay every request (default: keep the
#                             CLI session of each conversation)
#   CLAUDE_GATE_SESSION_MAX   conversations kept (8)
#   CLAUDE_GATE_SESSION_IDLE  seconds an idle one is kept (900)
#   CLAUDE_GATE_EFFORT        effort when a request names none (low; cli)
#   CLAUDE_GATE_MAX_BODY      largest request body, bytes (64 MB)
#   CLAUDE_GATE_MAX_TOOL_CHARS / CLAUDE_GATE_MAX_TOOL_TOKENS
#                             largest tool result passed whole (4M chars,
#                             1M tokens; the CLI's own are 100K and 25K)
#
# A client that hangs up stops its turn (handler_cancellation): the CLI is
# interrupted and the conversation dropped.
#
# Billing guard: if ANTHROPIC_API_KEY is set, the CLI silently prefers it
# over subscription auth.  serve-claude-gate.sh unsets it; we also refuse to
# start unless CLAUDE_GATE_ALLOW_API_KEY=1 explicitly overrides.

import asyncio
import dataclasses
import hashlib
import ipaddress
import json
import re
import logging
import os
import tempfile
import time
import uuid

from aiohttp import web

log = logging.getLogger("claude-gate")


def cli_stderr(line):
    line = line.rstrip()
    if line:
        log.warning("cli: %s", line)
        if "root/sudo" in line:
            log.error("the Claude CLI refuses bypassPermissions as root: run the gate as an ordinary user")

HOST = os.environ.get("CLAUDE_GATE_HOST", "127.0.0.1")
PORT = int(os.environ.get("CLAUDE_GATE_PORT", "11435"))
MOCK = os.environ.get("CLAUDE_GATE_MOCK", "") == "1"
HOLD_TIMEOUT = float(os.environ.get("CLAUDE_GATE_HOLD_TIMEOUT", "1800"))
DEFAULT_MODEL = os.environ.get("CLAUDE_GATE_MODEL", "sonnet")
# Conversations kept live between requests (see Conversation).  0 = every
# user turn is a fresh session with the history replayed as text.
SESSIONS = os.environ.get("CLAUDE_GATE_SESSIONS", "1") != "0"
SESSION_IDLE = float(os.environ.get("CLAUDE_GATE_SESSION_IDLE", "900"))
SESSION_MAX = int(os.environ.get("CLAUDE_GATE_SESSION_MAX", "8"))
MAX_BODY = int(os.environ.get("CLAUDE_GATE_MAX_BODY", str(64 << 20)))
MAX_TOOL_TOKENS = int(os.environ.get("CLAUDE_GATE_MAX_TOOL_TOKENS", "1000000"))
MAX_TOOL_CHARS = int(os.environ.get("CLAUDE_GATE_MAX_TOOL_CHARS", "4000000"))
# How hard the model thinks.  A request's reasoning_effort is what llmsrv
# sends when the session asks for thinking (`thinking` or `reasoning` in
# /mnt/llm/$id); with none, the session asked for none, which the CLI
# cannot do (it thinks by default, and `thinking: disabled` changed nothing
# on the models tried), so it is given the least: CLAUDE_GATE_EFFORT,
# default low.  Measured, a turn's answer took 4.5-5.7K output tokens at the
# CLI's default and 0.6-2K at low.  CLAUDE_GATE_EFFORT=cli leaves it to the
# CLI.
EFFORTS = ("low", "medium", "high", "xhigh", "max")
DEFAULT_EFFORT = os.environ.get("CLAUDE_GATE_EFFORT", "low")
if DEFAULT_EFFORT not in EFFORTS:
    DEFAULT_EFFORT = ""


def effort_for(body):
    e = body.get("reasoning_effort")
    if isinstance(e, str) and e in EFFORTS:
        return e
    return DEFAULT_EFFORT

# Models advertised on /v1/models — the CLI accepts these aliases directly,
# and llmsrv/Settings surface them in the model picker via /mnt/llm/models.
# The list is a convenience, not a whitelist.
ADVERTISED_MODELS = [m.strip() for m in os.environ.get(
    "CLAUDE_GATE_MODELS", "").split(",") if m.strip()] or ["sonnet", "opus", "haiku"]

# Claude Code built-in tools that must never run under the gate: nerva owns
# tool execution and policy.  Belt (tools=[] where the SDK supports it) and
# braces (explicit disallow list for older SDKs).
BUILTIN_TOOLS = [
    "Bash", "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Glob",
    "Grep", "WebFetch", "WebSearch", "Task", "TodoWrite", "KillShell",
    "BashOutput", "ExitPlanMode",
]


# What a request with no system prompt of its own is given (llmsrv's
# summary request is one).
NEUTRAL_SYSTEM = "You are a helpful assistant."

# A session runs the CLI, which brings in what it finds for its working
# directory and its user: the project's auto-memory (keyed by the
# directory), the organisation's.  The gate's working directory is
# wherever it was started, the InferNode checkout as often as not, and
# every agent served was given that checkout's memory index (the host
# user's notes) as context, and could repeat it.  Each turn runs in a
# different empty directory, removed when the turn ends, with memory off.
SESSION_ENV = {
    "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
    "CLAUDE_CODE_DISABLE_ORG_MEMORY": "1",
}


# ── usage ──────────────────────────────────────────────────────────
#
# What one HTTP response cost, counted per API call from the stream's own
# message_start and message_delta events.  The SDK's ResultMessage totals
# the whole query, which spans every request of a held tool loop, and its
# input_tokens leave out what was read from or written to the cache: given
# as the response's usage, llmsrv took a context of a few dozen tokens for a
# full one, and nothing showed what the cache did.

class Usage:
    def __init__(self):
        self.calls = 0
        self.input = 0          # uncached input, all calls
        self.cache_read = 0
        self.cache_write = 0
        self.output = 0
        self.context = 0        # the last call's whole prompt

    def start(self, u):
        """A message_start's usage: one API call's input side."""
        u = u or {}
        i = int(u.get("input_tokens") or 0)
        r = int(u.get("cache_read_input_tokens") or 0)
        w = int(u.get("cache_creation_input_tokens") or 0)
        self.calls += 1
        self.input += i
        self.cache_read += r
        self.cache_write += w
        self.context = i + r + w
        self.output += int(u.get("output_tokens") or 0)

    def delta(self, u):
        """A message_delta's usage: output_tokens is the call's running
        total, and message_start's figure is replaced by it."""
        u = u or {}
        if "output_tokens" in u:
            self._out_last = int(u.get("output_tokens") or 0)

    def end_call(self):
        out = getattr(self, "_out_last", None)
        if out is not None:
            self.output += out
            self._out_last = None

    def openai(self):
        """OpenAI's usage object.  prompt_tokens is the last call's whole
        prompt (what llmsrv takes for the context's size); what was billed
        across the calls is in `gate`."""
        return {
            "prompt_tokens": self.context,
            "completion_tokens": self.output,
            "total_tokens": self.context + self.output,
            "prompt_tokens_details": {"cached_tokens": self.cache_read},
            "gate": {
                "api_calls": self.calls,
                "input_tokens": self.input,
                "cache_read_input_tokens": self.cache_read,
                "cache_creation_input_tokens": self.cache_write,
                "output_tokens": self.output,
            },
        }


# ── what the CLI did ────────────────────────────────────────────────
#
# Reported on /health, from the CLI's own messages and not from what it was
# asked for: a session's first message lists the tools it was given, and
# each API call's message_start names the model that answered, which need
# not be the one requested.

class Observed:
    def __init__(self):
        self.cli_version = None
        self.sessions = 0           # sessions that said what they were given
        self.foreign_tools = set()  # tools offered that no caller sent
        self.models = {}            # model -> API calls it answered
        self.stop_reasons = {}      # why each of those ended
        self.limit_resets_at = None # when a limit that refused us ends

    def init(self, data):
        self.sessions += 1
        self.cli_version = data.get("claude_code_version") or self.cli_version
        self.foreign_tools.update(
            t for t in data.get("tools") or [] if not t.startswith("mcp__nerva__"))

    def event(self, ev):
        kind = ev.get("type")
        if kind == "message_start":
            m = (ev.get("message") or {}).get("model") or "unknown"
            self.models[m] = self.models.get(m, 0) + 1
        elif kind == "message_delta":
            r = (ev.get("delta") or {}).get("stop_reason")
            if r:
                self.stop_reasons[r] = self.stop_reasons.get(r, 0) + 1

    def limit(self, info):
        self.limit_resets_at = (getattr(info, "resets_at", None)
                                if getattr(info, "status", "") == "rejected" else None)

    def retry_after(self):
        if self.limit_resets_at is None:
            return None
        left = self.limit_resets_at - time.time()
        return round(left, 3) if left > 0 else None

    def health(self):
        return {
            "cli_version": self.cli_version,
            "cli_sessions": self.sessions,
            "foreign_tools": sorted(self.foreign_tools),
            "models_served": dict(self.models),
            "stop_reasons": dict(self.stop_reasons),
        }


OBSERVED = Observed()


# ── turn state ─────────────────────────────────────────────────────

class Rendezvous:
    """Meeting point between an SDK tool handler and the tool result that
    arrives on a later HTTP request.  Either side may arrive first."""

    def __init__(self):
        self.future = asyncio.get_event_loop().create_future()

    def resolve(self, content: str, is_error: bool):
        if not self.future.done():
            self.future.set_result((content, is_error))

    async def wait(self):
        return await self.future


class Turn:
    """One in-flight generation: an SDK query (or mock task) plus the queue
    of events the currently-waiting HTTP request consumes."""

    def __init__(self, model: str, workdir: bool = True):
        self.id = "turn-" + uuid.uuid4().hex[:12]
        self.model = model
        self.events = asyncio.Queue()      # ("tool_calls", [...] ) | ("final", text, usage) | ("error", msg)
        self.text_acc = ""                 # assistant text since the last emit
        self.api_error = None              # (kind, the CLI's text) of a failed API call
        self.rendezvous = {}               # argkey -> [Rendezvous] handlers waiting
        self.delivered = {}                # argkey -> [Rendezvous] results not yet claimed
        self.id_to_argkey = {}             # tool_use id -> argkey
        self.sent = set()                  # ids sent to the caller, unanswered
        self.task = None                   # backend driver task
        self.last_activity = time.monotonic()
        # A fresh session's own; a kept conversation's turns use its.
        self.workdir = (tempfile.TemporaryDirectory(prefix="claude-gate-")
                        if workdir else None)
        self.usage = Usage()               # API calls since the last emit
        self.conv = None                   # the kept conversation it runs in
        self.effort = ""                   # the SDK's effort, "" the CLI's
        self.given = None                  # hashes of the messages last sent for it

    def touch(self):
        self.last_activity = time.monotonic()

    @staticmethod
    def argkey(name: str, args) -> str:
        return name + "\x00" + json.dumps(args, sort_keys=True, separators=(",", ":"))

    def register_tool_use(self, tool_use_id: str, name: str, args):
        self.id_to_argkey[tool_use_id] = self.argkey(name, args)

    # Calls are matched to results by (name, args), first come first
    # served: the SDK's handler is told no tool_use id.  A rendezvous is
    # taken off its queue by whichever side meets it second, so each one
    # serves one call.  (Left on the queue once used, the next identical
    # call in the turn met the spent one and was handed the earlier call's
    # result: a file read again after it was changed read as it had been.)
    def deliver_result(self, tool_use_id: str, content: str, is_error: bool) -> bool:
        key = self.id_to_argkey.get(tool_use_id)
        if key is None:
            return False
        self.sent.discard(tool_use_id)
        waiting = self.rendezvous.get(key)
        if waiting:
            waiting.pop(0).resolve(content, is_error)
            return True
        # The result came before its handler: kept for it.
        rv = Rendezvous()
        rv.resolve(content, is_error)
        self.delivered.setdefault(key, []).append(rv)
        return True

    def pop_rendezvous(self, name: str, args):
        """Called from an SDK tool handler: the result for this call,
        already arrived or to wait for."""
        key = self.argkey(name, args)
        early = self.delivered.get(key)
        if early:
            return early.pop(0)
        rv = Rendezvous()
        self.rendezvous.setdefault(key, []).append(rv)
        return rv

    def cancel(self):
        if self.task is not None and not self.task.done():
            self.task.cancel()

    def close(self):
        if self.workdir is not None:
            workdir = self.workdir
            self.workdir = None
            # A final event can be consumed just before the SDK generator's
            # task returns.  Let its teardown finish with a valid cwd, then
            # remove the directory; cancelled held turns take the same path.
            if self.task is not None and not self.task.done():
                self.task.add_done_callback(lambda _task: workdir.cleanup())
            else:
                workdir.cleanup()


class TurnTable:
    """Held turns, addressable by tool_call id for continuation requests."""

    def __init__(self):
        self.by_toolcall = {}   # tool_use id -> Turn
        self.turns = set()

    def hold(self, turn: Turn, tool_use_ids):
        self.turns.add(turn)
        for tid in tool_use_ids:
            self.by_toolcall[tid] = turn

    def find(self, tool_use_id: str):
        return self.by_toolcall.get(tool_use_id)

    def drop(self, turn: Turn):
        self.turns.discard(turn)
        for tid in [t for t, v in self.by_toolcall.items() if v is turn]:
            del self.by_toolcall[tid]
        turn.close()

    async def reap_stale(self):
        while True:
            await asyncio.sleep(min(60.0, max(1.0, HOLD_TIMEOUT / 2)))
            now = time.monotonic()
            for turn in list(self.turns):
                if now - turn.last_activity > HOLD_TIMEOUT:
                    log.warning("reaping stale turn %s (idle %.0fs)",
                                turn.id, now - turn.last_activity)
                    turn.cancel()
                    self.drop(turn)


TURNS = TurnTable()


# ── kept conversations (CLAUDE_GATE_SESSIONS=1) ───────────────────
#
# llmsrv sends the whole history with every request.  Replayed into a fresh
# CLI session each user turn, as one block of text, none of it could be read
# from the prompt cache: the block was new each time, so it was written to
# the cache (at twice the input price, for the CLI's hour-long entries) and
# never read back.  Kept instead: the CLI session that answered a request
# stays open, and a request that continues it -- the same messages it was
# given, then its answer, then the user's next -- is sent only the new user
# text.  The session's own history is the cached prefix.  Anything else (a
# compacted or edited history, other tools, another model) starts afresh.

def msghash(m):
    """A message as llmsrv sends it, for comparing one request's history
    with an earlier one's."""
    calls = [((tc.get("function") or {}).get("name"),
              (tc.get("function") or {}).get("arguments"))
             for tc in m.get("tool_calls") or []]
    c = m.get("content")
    if not isinstance(c, str):
        c = json.dumps(c, sort_keys=True)
    raw = json.dumps([m.get("role"), c, calls, m.get("tool_call_id")])
    return hashlib.sha256(raw.encode()).hexdigest()


def signature(model, system_prompt, tooldefs, effort=""):
    raw = json.dumps([model, system_prompt, tooldefs, effort], sort_keys=True)
    return hashlib.sha256(raw.encode()).hexdigest()


class Conversation:
    def __init__(self, sig):
        self.id = "conv-" + uuid.uuid4().hex[:12]
        self.sig = sig
        self.prefix = None          # hashes of the messages answered last
        self.answer = None          # the answer given to them (textof)
        self.queue = asyncio.Queue()
        self.turn = None
        self.task = None
        self.busy = True
        self.closed = False
        self.last_used = time.monotonic()
        self.workdir = tempfile.TemporaryDirectory(prefix="claude-gate-")

    def continues(self, sig, hashes, history):
        """The user messages that follow this conversation's last answer in
        history, or None if history does not continue it."""
        if self.busy or self.closed or self.prefix is None or sig != self.sig:
            return None
        n = len(self.prefix)
        if len(hashes) < n + 2 or hashes[:n] != self.prefix:
            return None
        if history[n].get("role") != "assistant" or history[n].get("tool_calls"):
            return None
        # The answer must be this session's: two conversations that began
        # alike have the same prefix, and only the answers tell them apart.
        if textof(history[n].get("content")) != self.answer:
            return None
        rest = history[n + 1:]
        if not all(m.get("role") == "user" for m in rest):
            return None
        return rest

    def close(self):
        if self.task is not None and not self.task.done():
            self.queue.put_nowait((None, None))


CONVS = set()


def find_conversation(sig, hashes, history):
    for conv in CONVS:
        rest = conv.continues(sig, hashes, history)
        if rest is not None:
            return conv, rest
    return None, None


def make_room():
    """At most SESSION_MAX conversations: the least recently used idle one
    goes."""
    idle = sorted((c for c in CONVS if not c.busy), key=lambda c: c.last_used)
    while len(CONVS) >= SESSION_MAX and idle:
        c = idle.pop(0)
        CONVS.discard(c)
        c.close()


# ── request parsing ────────────────────────────────────────────────

def split_messages(messages):
    """(system_prompt, history, trailing_tool_results).  History keeps the
    original dicts; trailing tool-role messages are the continuation
    payload when a turn is held."""
    system_parts = []
    history = []
    for m in messages:
        if m.get("role") == "system":
            system_parts.append(plain(m.get("content")))
        else:
            history.append(m)
    trailing_tools = []
    while history and history[-1].get("role") == "tool":
        trailing_tools.insert(0, history.pop())
    return "\n\n".join(p for p in system_parts if p), history, trailing_tools


def plain(content):
    """A message's content as text.  llmsrv sends strings; OpenAI's content
    parts ([{"type": "text", "text": ...}]) are taken as their text, and
    anything else as its JSON."""
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(p.get("text", "") if isinstance(p, dict) else str(p)
                       for p in content)
    return json.dumps(content)


def render_transcript(history):
    """Render prior turns into a prompt for a fresh SDK query.  llmsrv keeps
    the canonical history and sends it in full every call; the SDK session
    is per-turn, so earlier turns are replayed as text."""
    if not history:
        return ""
    lines = []
    for m in history[:-1]:
        role = m.get("role", "user")
        content = plain(m.get("content"))
        if role == "assistant" and m.get("tool_calls"):
            for tc in m["tool_calls"]:
                fn = tc.get("function", {})
                lines.append("assistant called tool %s(%s)"
                             % (fn.get("name", "?"), fn.get("arguments", "{}")))
            if content:
                lines.append("assistant: " + content)
        elif role == "tool":
            lines.append("tool result [%s]: %s" % (m.get("tool_call_id", "?"), content))
        else:
            lines.append("%s: %s" % (role, content))
    last = history[-1]
    prompt = plain(last.get("content"))
    if last.get("role") == "tool":
        # Recovery path: gate restarted mid-loop; replay results as text.
        lines.append("tool result [%s]: %s" % (last.get("tool_call_id", "?"), prompt))
        prompt = "Continue, given the tool results above."
    if lines:
        return ("<conversation_history>\n" + "\n".join(lines) +
                "\n</conversation_history>\n\n" + prompt)
    return prompt


def map_model(model: str) -> str:
    if not model:
        return DEFAULT_MODEL
    return model


# ── OpenAI response shaping ────────────────────────────────────────

def completion_body(model, text, tool_calls, finish_reason, usage):
    msg = {"role": "assistant", "content": text}
    if tool_calls:
        msg["tool_calls"] = tool_calls
    if not isinstance(usage, dict):
        usage = {"prompt_tokens": 0, "completion_tokens": usage,
                 "total_tokens": usage}
    return {
        "id": "chatcmpl-" + uuid.uuid4().hex[:16],
        "object": "chat.completion",
        "created": int(time.time()),
        "model": model,
        "choices": [{
            "index": 0,
            "message": msg,
            "finish_reason": finish_reason,
        }],
        "usage": usage,
    }


def toolcalls_json(tool_uses):
    """tool_uses: list of (id, name, args-dict) → OpenAI tool_calls.
    `arguments` MUST be a JSON string — llmclient.b picks String."""
    out = []
    for i, (tid, name, args) in enumerate(tool_uses):
        out.append({
            "index": i,
            "id": tid,
            "type": "function",
            "function": {
                "name": name,
                "arguments": json.dumps(args, separators=(",", ":")),
            },
        })
    return out


# The CLI's kinds of failed API call, as the status and error type the
# caller is answered with: a revoked or expired login is the caller's to
# hear about (401, "authentication_error"), not a model's reply.
API_ERRORS = {
    "authentication_failed": (401, "authentication_error"),
    "billing_error": (402, "billing_error"),
    "rate_limit": (429, "usage_limit"),
    "invalid_request": (400, "invalid_request_error"),
    "server_error": (502, "api_error"),
}


def api_error_event(err, api_status=None):
    kind, said = err
    status, etype = API_ERRORS.get(kind, (502, "api_error"))
    if kind == "authentication_failed":
        msg = ("claude-gate: the Claude login was refused (%s); run `claude` "
               "and /login, then try again" % (said or kind))
    else:
        msg = "claude-gate: the API call failed: %s%s" % (
            kind, (" (%s)" % said) if said else "")
    if api_status:
        msg += " [HTTP %s]" % api_status
    # The same request can be sent again later: said as codex-gate says it.
    # Only the CLI's own report of a failed call comes here, never a model's
    # words, so a reply cannot ask for its request to be repeated.
    retry = None
    if kind == "rate_limit":
        retry = {"reason": "usage_limit"}
        delay = OBSERVED.retry_after()
        if delay is not None:
            retry["retry_after"] = delay
    elif kind == "server_error" and api_status == 529:
        status, etype = 503, "model_capacity"
        retry = {"reason": "model_capacity"}
    if retry is not None:
        retry.update(code=etype, retryable=True)
    return ("error", msg, (status, etype, retry or {}))


async def respond_event(request, turn, event, stream):
    """Translate a turn event into the HTTP response for this request."""
    kind = event[0]
    if kind == "error":
        TURNS.drop(turn)
        status, etype, retry = event[2] if len(event) > 2 else (502, "gate_error", {})
        return web.json_response(
            {"error": {"message": event[1], "type": etype, **retry}}, status=status)

    if kind == "tool_calls":
        tool_uses = event[1]
        tcs = toolcalls_json(tool_uses)
        text = event[2]
        body = completion_body(turn.model, text, tcs, "tool_calls", event[3])
        TURNS.hold(turn, [t[0] for t in tool_uses])
        turn.sent.update(t[0] for t in tool_uses)
        turn.touch()
    else:  # final
        body = completion_body(turn.model, event[1], None, "stop", event[2])
        TURNS.drop(turn)

    if not stream:
        return web.json_response(body)

    # Single-chunk SSE: llmclient's SSE parser accumulates deltas, so one
    # complete delta chunk + usage + [DONE] is valid and sufficient.
    resp = web.StreamResponse(headers={
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-cache",
    })
    await resp.prepare(request)
    choice = body["choices"][0]
    delta = {"role": "assistant", "content": choice["message"]["content"]}
    if choice["message"].get("tool_calls"):
        delta["tool_calls"] = choice["message"]["tool_calls"]
    chunk = {
        "id": body["id"], "object": "chat.completion.chunk",
        "created": body["created"], "model": body["model"],
        "choices": [{"index": 0, "delta": delta, "finish_reason": None}],
    }
    await resp.write(b"data: " + json.dumps(chunk).encode() + b"\n\n")
    fin = {
        "id": body["id"], "object": "chat.completion.chunk",
        "created": body["created"], "model": body["model"],
        "choices": [{"index": 0, "delta": {}, "finish_reason": choice["finish_reason"]}],
        "usage": body["usage"],
    }
    await resp.write(b"data: " + json.dumps(fin).encode() + b"\n\n")
    await resp.write(b"data: [DONE]\n\n")
    await resp.write_eof()
    return resp


# ── SDK backend ────────────────────────────────────────────────────

if not MOCK:
    from claude_agent_sdk import (  # noqa: E402
        AssistantMessage, ClaudeAgentOptions, ClaudeSDKClient, ResultMessage, TextBlock,
        ToolUseBlock, create_sdk_mcp_server, query, tool,
    )

    _OPT_FIELDS = {f.name for f in dataclasses.fields(ClaudeAgentOptions)}

    # The CLI reports a response one content block per AssistantMessage, so
    # the parallel tool calls of one response arrive as several messages.
    # With the raw stream events the response's end (message_stop) is
    # known, and its calls go to llmsrv as one batch.  An SDK without them
    # falls back to a batch per message: correct, one call per round trip.
    try:
        from claude_agent_sdk import StreamEvent  # noqa: E402
    except ImportError:
        StreamEvent = None
    COALESCE = StreamEvent is not None and "include_partial_messages" in _OPT_FIELDS

    # The options that keep the CLI's own tools, settings, MCP servers and
    # prompt out of a turn.  make_options drops what the SDK does not know,
    # so an SDK without one of them runs, and is not reported as hardened.
    HARDENED = {"tools", "disallowed_tools", "setting_sources",
                "strict_mcp_config", "system_prompt", "env"} <= _OPT_FIELDS

    # Past maxResultSizeChars (100K by default) the CLI keeps a tool's
    # result in a file and shows the model a preview and the path, which it
    # cannot read: the CLI's own tools are off.  The caller's tools decide
    # how much they return, so their results go to the model whole.
    try:
        from claude_agent_sdk import ToolAnnotations  # noqa: E402
        TOOL_KW = {"annotations": ToolAnnotations(maxResultSizeChars=MAX_TOOL_CHARS)}
    except ImportError:
        TOOL_KW = {}

    def make_options(**kw):
        dropped = [k for k in kw if k not in _OPT_FIELDS]
        if dropped:
            log.debug("ClaudeAgentOptions: dropping unsupported %s", dropped)
        return ClaudeAgentOptions(**{k: v for k, v in kw.items() if k in _OPT_FIELDS})

    def build_mcp_tools(current, tooldefs):
        """current() is the turn a call belongs to: one turn for a fresh
        session, whichever turn a kept conversation is running for one."""
        handlers = []
        for td in tooldefs:
            fn = td.get("function", {})
            name = fn.get("name", "tool")
            desc = fn.get("description", "")
            schema = fn.get("parameters") or {"type": "object", "properties": {}}

            def make_handler(tool_name):
                async def handler(args):
                    turn = current()
                    rv = turn.pop_rendezvous(tool_name, args)
                    turn.touch()
                    content, is_error = await rv.wait()
                    turn.touch()
                    out = {"content": [{"type": "text", "text": content}]}
                    if is_error:
                        out["is_error"] = True
                    return out
                return handler

            handlers.append(tool(name, desc, schema, **TOOL_KW)(make_handler(name)))
        return handlers

    def with_tool_names(system_prompt, tooldefs):
        """The SDK serves the caller's tools as mcp__nerva__<name>, while the
        caller's prompt names them bare (read, write, task).  Without saying
        so, the model calls the bare name, fails, retries with the prefix,
        and tells the user about it."""
        if not tooldefs:
            return system_prompt
        names = [td.get("function", {}).get("name", "") for td in tooldefs]
        names = [n for n in names if n]
        note = ("\n\n<tool_names>The tools named in these instructions are "
                "available to you as mcp__nerva__<name>: " +
                ", ".join("%s is mcp__nerva__%s" % (n, n) for n in names) +
                ". Call them by those names; when you mention a tool to the "
                "user, use its plain name.</tool_names>")
        return (system_prompt or "") + note

    def sdk_options(model, system_prompt, tooldefs, cwd, current, effort):
        mcp_servers = {}
        allowed = []
        if tooldefs:
            server = create_sdk_mcp_server(
                name="nerva", version="1.0.0",
                tools=build_mcp_tools(current, tooldefs))
            mcp_servers["nerva"] = server
            allowed = ["mcp__nerva__" + td.get("function", {}).get("name", "")
                       for td in tooldefs]
        return make_options(
            model=map_model(model),
            # Never None: with none, the CLI's own prompt is used, and
            # with it the host's (its working directory, its git, its
            # rules), which went into a session's summary as if it
            # were the session's.
            system_prompt=with_tool_names(system_prompt, tooldefs) or NEUTRAL_SYSTEM,
            mcp_servers=mcp_servers,
            allowed_tools=allowed,
            disallowed_tools=list(BUILTIN_TOOLS),
            tools=[],                        # dropped if SDK predates it
            permission_mode="bypassPermissions",
            # The CLI's own standard error, in the gate's log: a CLI that
            # will not start (as root it refuses bypassPermissions) was
            # only "exit code 1, check stderr output", with no stderr.
            stderr=cli_stderr,
            setting_sources=[],              # never load host CLAUDE.md etc.
            strict_mcp_config=True,          # ignore host MCP configs
            max_turns=100,
            include_partial_messages=COALESCE,
            cwd=cwd,
            **({"effort": effort} if effort else {}),
            # MAX_MCP_OUTPUT_TOKENS: past it (25000 by default) the CLI
            # saves a tool's result to a file and gives the model the path
            # to read -- with no tool to read it, since the CLI's own are
            # off.  The caller's tools decide how much they return.
            env={**SESSION_ENV,
                 "MCP_TOOL_TIMEOUT": str(int(HOLD_TIMEOUT * 1000)),
                 "MAX_MCP_OUTPUT_TOKENS": str(MAX_TOOL_TOKENS)},
        )

    async def pump(turn, messages):
        """Run one user turn's messages into turn.events: tool_calls
        batches as they complete, then final (or error)."""
        usage_tokens = 0
        tool_uses = []

        def take_usage():
            if not COALESCE:
                return usage_tokens
            u, turn.usage = turn.usage, Usage()
            return u.openai()

        async def flush():
            nonlocal tool_uses
            if tool_uses:
                text, turn.text_acc = turn.text_acc, ""
                await turn.events.put(("tool_calls", tool_uses, text, take_usage()))
                tool_uses = []

        async for message in messages:
            if COALESCE and isinstance(message, StreamEvent):
                ev = message.event or {}
                kind = ev.get("type")
                OBSERVED.event(ev)
                if message.parent_tool_use_id is None:
                    if kind == "message_start":
                        turn.usage.start((ev.get("message") or {}).get("usage"))
                    elif kind == "message_delta":
                        turn.usage.delta(ev.get("usage"))
                    elif kind == "message_stop":
                        turn.usage.end_call()
                if kind == "message_stop":
                    await flush()
                continue
            if isinstance(message, AssistantMessage):
                if getattr(message, "error", None):
                    # A failed API call: the CLI writes its own text in
                    # the model's place ("Authentication error · ..."),
                    # which is no answer and must not reach a history.
                    turn.api_error = (message.error, "".join(
                        b.text for b in message.content if isinstance(b, TextBlock)))
                    continue
                for block in message.content:
                    if isinstance(block, TextBlock):
                        turn.text_acc += block.text
                    elif isinstance(block, ToolUseBlock):
                        # The SDK reports MCP tools as mcp__nerva__<name>;
                        # nerva dispatches on the bare name, and the
                        # handler's rendezvous key uses it too.  Any other
                        # name is a tool the model asked for that is not
                        # there (Bash, Write: the CLI's own are off): the
                        # CLI answers it with an error itself, and the
                        # caller, who never offered it, is not asked.
                        if not block.name.startswith("mcp__nerva__"):
                            log.info("turn %s: the model asked for %r, which is not "
                                     "the caller's; the CLI refuses it", turn.id,
                                     block.name[:64])
                            continue
                        name = block.name[len("mcp__nerva__"):]
                        turn.register_tool_use(block.id, name, block.input)
                        tool_uses.append((block.id, name, block.input))
                if not COALESCE:
                    await flush()
                continue
            if type(message).__name__ == "RateLimitEvent":
                OBSERVED.limit(message.rate_limit_info)
                continue
            if type(message).__name__ == "SystemMessage" and \
                    getattr(message, "subtype", "") == "init":
                OBSERVED.init(getattr(message, "data", None) or {})
                continue
            if type(message).__name__ == "SystemMessage" and \
                    getattr(message, "subtype", "") == "api_retry":
                # The CLI retries a refused login for two minutes before it
                # says so; a revoked or expired login is not mended by
                # waiting, so the caller hears at the first refusal.
                d = getattr(message, "data", None) or {}
                if d.get("error") == "authentication_failed" or \
                        d.get("error_status") in (401, 403):
                    await turn.events.put(api_error_event(
                        ("authentication_failed", ""), d.get("error_status")))
                    return False
                log.info("turn %s: the CLI retries its API call (%s, attempt %s)",
                         turn.id, d.get("error_status") or d.get("error"), d.get("attempt"))
                continue
            # Status notices can arrive mid-response; anything else
            # follows it, and calls are never held past that.
            if type(message).__name__ != "SystemMessage":
                await flush()
            if isinstance(message, ResultMessage):
                u = getattr(message, "usage", None) or {}
                usage_tokens = int(u.get("input_tokens", 0)) + int(u.get("output_tokens", 0))
                text = turn.text_acc
                turn.text_acc = ""
                text = text or (getattr(message, "result", None) or "")
                if turn.api_error:
                    await turn.events.put(api_error_event(
                        turn.api_error, getattr(message, "api_error_status", None)))
                    return False
                if getattr(message, "is_error", False) and not text:
                    await turn.events.put(("error", "claude-gate: SDK error result"))
                    return False
                await turn.events.put(("final", text, take_usage()))
                return True
        await turn.events.put(("final", turn.text_acc, take_usage()))
        return True

    async def sdk_turn(turn, system_prompt, prompt, tooldefs):
        try:
            options = sdk_options(turn.model, system_prompt, tooldefs,
                                  turn.workdir.name, lambda: turn, turn.effort)
            await pump(turn, query(prompt=prompt, options=options))
        except asyncio.CancelledError:
            raise
        except Exception as e:
            log.exception("sdk turn %s failed", turn.id)
            await turn.events.put(("error", "claude-gate: %s" % e))

    async def conversation_worker(conv, options):
        """Owns one ClaudeSDKClient (its cancel scopes must open and close
        in one task) and runs the conversation's turns on it in order."""
        try:
            async with ClaudeSDKClient(options) as client:
                while True:
                    try:
                        turn, prompt = await asyncio.wait_for(
                            conv.queue.get(), SESSION_IDLE)
                    except asyncio.TimeoutError:
                        log.info("conversation %s idle, closed", conv.id)
                        return
                    if turn is None:
                        return
                    conv.turn = turn
                    try:
                        await client.query(prompt)
                        ok = await pump(turn, client.receive_response())
                    except asyncio.CancelledError:
                        raise
                    except Exception as e:
                        log.exception("conversation %s failed", conv.id)
                        await turn.events.put(("error", "claude-gate: %s" % e))
                        return
                    if not ok:
                        return
        except asyncio.CancelledError:
            raise
        except Exception as e:
            log.exception("conversation %s could not start", conv.id)
            if conv.turn is not None:
                await conv.turn.events.put(("error", "claude-gate: %s" % e))
        finally:
            conv.closed = True
            CONVS.discard(conv)
            conv.workdir.cleanup()


# ── mock backend (CLAUDE_GATE_MOCK=1) ──────────────────────────────

MOCK_SLEEPING = set()   # mock turns asleep in MOCK_SLEEP, for /health


async def mock_turn(turn, system_prompt, prompt, tooldefs):
    """Deterministic stand-in.  The last of these words in the prompt
    decides what it does (a replayed history holds earlier ones):
    `MOCK_TOOL_CALL <name> <json>` one tool round trip;
    `MOCK_TOOL_CALLS <name> <json> ;; ...` several calls in one response;
    `MOCK_SLEEP <s>` a turn that takes a while; `MOCK_SAY <word>` answers
    the word; `MOCK_EFFORT` answers the turn's effort; `MOCK_API_ERROR <kind>` fails
    as the CLI's API call does (authentication_failed, rate_limit...);
    otherwise echoes."""
    try:
        # A word counts where it begins a message (a line, or after a
        # transcript's "user: "): one quoted inside another's arguments
        # (a task's brief) is not an instruction to this turn.
        last = None
        for m in re.finditer(r"(?:^|\n|: )(MOCK_TOOL_CALLS|MOCK_TOOL_CALL|MOCK_SLEEP|MOCK_SAY|MOCK_EFFORT|MOCK_API_ERROR)\b",
                             prompt):
            last = m
        which = last.group(1) if last else None
        if which and which.startswith("MOCK_TOOL") and not tooldefs:
            which = None
        rest = prompt[last.end(1):] if which else ""
        if which == "MOCK_SLEEP":
            # A turn that takes a while: for clients that hang up mid-turn.
            secs = float(rest.split()[0])
            MOCK_SLEEPING.add(turn.id)
            try:
                await asyncio.sleep(secs)
            finally:
                MOCK_SLEEPING.discard(turn.id)
            await turn.events.put(("final", "MOCK_SLEPT: %g" % secs, 1))
        elif which == "MOCK_SAY":
            # The word asked for, and whether the prompt replayed the history.
            word = rest.split()[0]
            replayed = " REPLAYED" if "<conversation_history>" in prompt else ""
            await turn.events.put(("final", "MOCK_SAID: %s%s" % (word, replayed), 1))
        elif which == "MOCK_API_ERROR":
            # The CLI's API call failed, as with a revoked login: what
            # pump() makes of an AssistantMessage that carries an error.
            kind = rest.split()[0]
            await turn.events.put(api_error_event(
                (kind, "Authentication error · This may be a temporary network issue"), 401))
        elif which == "MOCK_EFFORT":
            await turn.events.put(("final", "MOCK_EFFORT: %s" % (turn.effort or "cli"), 1))
        elif which == "MOCK_TOOL_CALLS":
            # Several calls in one model response; the answer names each
            # result in the order asked.
            calls = []
            for spec in rest.split(";;"):
                name, args = spec.strip().split(" ", 1)
                args = json.JSONDecoder().raw_decode(args.strip())[0]
                tid = "toolu_mock_" + uuid.uuid4().hex[:8]
                turn.register_tool_use(tid, name, args)
                calls.append((tid, name, args, turn.pop_rendezvous(name, args)))
            await turn.events.put(("tool_calls", [c[:3] for c in calls], "", 0))
            got = []
            for c in calls:
                content, is_error = await c[3].wait()
                got.append("TOOL_RESULT_WAS: %s%s" % (content, " (is_error)" if is_error else ""))
            await turn.events.put(("final", " | ".join(got), 7))
        elif which == "MOCK_TOOL_CALL":
            parts = rest.strip().split(" ", 1)
            name = parts[0]
            # The call's JSON, and whatever a replayed transcript has after it.
            args = (json.JSONDecoder().raw_decode(parts[1].strip())[0]
                    if len(parts) > 1 else {})
            tid = "toolu_mock_" + uuid.uuid4().hex[:8]
            turn.register_tool_use(tid, name, args)
            rv = turn.pop_rendezvous(name, args)
            await turn.events.put(("tool_calls", [(tid, name, args)], "", 0))
            content, is_error = await rv.wait()
            suffix = " (is_error)" if is_error else ""
            await turn.events.put(("final", "TOOL_RESULT_WAS: %s%s" % (content, suffix), 7))
        else:
            await turn.events.put(("final", "MOCK_REPLY: " + prompt[-200:], 5))
    except asyncio.CancelledError:
        raise
    except Exception as e:
        await turn.events.put(("error", "mock: %s" % e))


async def mock_conversation_worker(conv, system_prompt, tooldefs):
    """The mock's kept conversation: the turns given it run in order, each
    seeing only the prompt sent (a continuation's new text alone)."""
    try:
        while True:
            try:
                turn, prompt = await asyncio.wait_for(conv.queue.get(), SESSION_IDLE)
            except asyncio.TimeoutError:
                return
            if turn is None:
                return
            conv.turn = turn
            await mock_turn(turn, system_prompt, prompt, tooldefs)
    finally:
        conv.closed = True
        CONVS.discard(conv)
        conv.workdir.cleanup()


# ── HTTP handlers ──────────────────────────────────────────────────

def malformed(body):
    """Why a request body is not one this gate can answer, or None."""
    if not isinstance(body, dict):
        return "request body is not a JSON object"
    messages = body.get("messages")
    if not isinstance(messages, list) or not messages:
        return "messages must be a non-empty list"
    for m in messages:
        if not isinstance(m, dict) or not isinstance(m.get("role"), str):
            return "each message must be an object with a role"
        for tc in m.get("tool_calls") or []:
            if not isinstance(tc, dict):
                return "tool_calls must be objects"
    if body.get("model") is not None and not isinstance(body.get("model"), str):
        return "model must be a string"
    tools = body.get("tools")
    if tools is not None and (not isinstance(tools, list)
                              or not all(isinstance(t, dict) for t in tools)):
        return "tools must be a list of objects"
    return None


async def chat_completions(request):
    try:
        body = await request.json()
    except Exception:
        return web.json_response(
            {"error": {"message": "invalid JSON body"}}, status=400)

    bad = malformed(body)
    if bad:
        return web.json_response({"error": {"message": bad}}, status=400)
    messages = body.get("messages") or []
    tooldefs = body.get("tools") or []
    stream = bool(body.get("stream"))
    model = body.get("model") or DEFAULT_MODEL
    MODELS_ASKED.add(model)
    effort = effort_for(body)

    system_prompt, history, trailing_tools = split_messages(messages)
    answered = [msghash(m) for m in history + trailing_tools]

    # Continuation: trailing tool-role messages matching a held turn.
    if trailing_tools:
        turn = None
        for tm in trailing_tools:
            turn = TURNS.find(tm.get("tool_call_id", ""))
            if turn is not None:
                break
        # (A client may send the results alone; then there is none to compare.)
        if turn is not None and history and \
                turn.given != answered[:len(turn.given or [])]:
            # The history before these results is not the one this turn was
            # given: llmsrv has compacted it, to make the context smaller.
            # The CLI's session still holds all of it, so continuing there
            # would undo the compaction, and be asked for another at every
            # step: a long turn paid for a summary, longer each time, with
            # each of its calls.  The history as it now is starts afresh.
            log.info("%s: its history was rewritten; replaying it as given", turn.id)
            abandon(turn)
            turn = None
        elif turn is None:
            log.warning("tool results with no held turn — replaying as fresh query")
        if turn is not None:
            turn.touch()
            turn.given = answered
            for tm in trailing_tools:
                content = plain(tm.get("content"))
                is_error = content.startswith("Error:") or content.startswith("error:")
                turn.deliver_result(tm.get("tool_call_id", ""), content, is_error)
            # A request carries every result of the calls it answers; a
            # call sent and left out will never be answered, and the CLI
            # would wait for it: refused instead.
            for tid in list(turn.sent):
                log.warning("tool call %s given no result: refused", tid)
                turn.deliver_result(tid, "Error: no result was given for this call", True)
            return await answer_turn(request, turn, answered, stream)
        history = history + trailing_tools

    if SESSIONS:
        return await session_turn(request, model, system_prompt, history,
                                  tooldefs, stream, answered, effort)

    # Fresh turn.
    turn = Turn(model)
    turn.effort = effort
    turn.given = answered
    prompt = render_transcript(history)
    if not prompt:
        turn.close()
        return web.json_response(
            {"error": {"message": "no user content in messages"}}, status=400)

    driver = mock_turn if MOCK else sdk_turn
    turn.task = asyncio.create_task(driver(turn, system_prompt, prompt, tooldefs))
    return await answer_turn(request, turn, None, stream)


async def answer_turn(request, turn, answered, stream):
    """Wait for the turn's next event and answer this request with it.
    If the client goes away first (llmsrv's cancel, a timeout, the agent
    killed), the handler is cancelled: the turn would otherwise run on at
    the account's cost, and a kept conversation stay busy -- never
    continued, never evicted -- until its held turn was reaped.  Its
    session cannot be continued either: it holds a turn the client never
    saw.  So both go."""
    try:
        event = await turn.events.get()
        settle(turn, event, answered)
        return await respond_event(request, turn, event, stream)
    except asyncio.CancelledError:
        abandon(turn)
        raise


def abandon(turn):
    conv = turn.conv
    log.info("%s abandoned by its client%s", turn.id,
             (", %s closed" % conv.id) if conv is not None else "")
    if conv is not None:
        CONVS.discard(conv)
        conv.closed = True
        if conv.task is not None and not conv.task.done():
            conv.task.cancel()
    else:
        turn.cancel()
    TURNS.drop(turn)


def textof(content):
    """A message's text, whitespace collapsed: what a continuation's
    assistant message is compared with."""
    return " ".join(plain(content).split())


def settle(turn, event, answered):
    """A kept conversation's turn has answered: the messages it answered
    are what the next request must begin with to continue it."""
    conv = turn.conv
    if conv is None:
        return
    conv.last_used = time.monotonic()
    if event[0] == "final":
        conv.prefix = answered
        conv.answer = textof(event[1])
        conv.busy = False
    elif event[0] == "error":
        CONVS.discard(conv)
        conv.close()


async def session_turn(request, model, system_prompt, history, tooldefs,
                       stream, answered, effort):
    sig = signature(model, system_prompt, tooldefs, effort)
    hashes = [msghash(m) for m in history]
    conv, rest = find_conversation(sig, hashes, history)
    turn = Turn(model, workdir=False)
    turn.effort = effort
    turn.given = answered
    if conv is not None:
        prompt = "\n\n".join(plain(m.get("content")) for m in rest)
        log.debug("%s continues %s (%d messages kept)", turn.id, conv.id,
                  len(conv.prefix))
    else:
        prompt = render_transcript(history)
        if not prompt:
            turn.close()
            return web.json_response(
                {"error": {"message": "no user content in messages"}}, status=400)
        make_room()
        conv = Conversation(sig)
        CONVS.add(conv)
        if MOCK:
            worker = mock_conversation_worker(conv, system_prompt, tooldefs)
        else:
            options = sdk_options(model, system_prompt, tooldefs,
                                  conv.workdir.name, lambda: conv.turn, effort)
            worker = conversation_worker(conv, options)
        conv.task = asyncio.create_task(worker)
        log.debug("%s starts %s (%d messages replayed)", turn.id, conv.id,
                  len(history))
    conv.busy = True
    turn.conv = conv
    turn.task = conv.task
    conv.queue.put_nowait((turn, prompt))
    return await answer_turn(request, turn, answered, stream)


# The models requests have named, beside those advertised: llmsrv asks for
# claude-sonnet-5-5 where the picker showed sonnet, and looks here for its
# window.
MODELS_ASKED = set()
WINDOWS = {}        # model -> its context window, in tokens, as the CLI has it
WINDOW_WAIT = 10    # seconds the CLI is given to say


async def window(model):
    """The model's context window, or None.  The CLI knows it, and says so
    without an API call.  Not told, llmsrv takes 131072 for every model, and
    compacts a session of a 1M one at a tenth of its room."""
    if model in WINDOWS:
        return WINDOWS[model]
    try:
        n = await asyncio.wait_for(ask_window(model), WINDOW_WAIT)
    except Exception as e:
        log.warning("model %r: context window not known: %s", model, e or type(e).__name__)
        return None
    if isinstance(n, int) and n > 0:
        WINDOWS[model] = n
        return n
    return None


async def ask_window(model):
    if MOCK:
        return int(os.environ.get("CLAUDE_GATE_MOCK_WINDOW", "0"))
    with tempfile.TemporaryDirectory(prefix="claude-gate-") as cwd:
        options = sdk_options(model, "", [], cwd, None, "")
        async with ClaudeSDKClient(options) as client:
            return (await client.get_context_usage()).get("rawMaxTokens")


async def models(request):
    ids = ADVERTISED_MODELS + sorted(MODELS_ASKED - set(ADVERTISED_MODELS))
    windows = await asyncio.gather(*(window(m) for m in ids))
    data = [{"id": m, "object": "model", "owned_by": "anthropic",
             **({"context_window": w} if w else {})}
            for m, w in zip(ids, windows)]
    return web.json_response({"object": "list", "data": data})


async def health(request):
    return web.json_response({
        "status": "ok",
        "backend": "mock" if MOCK else "claude-agent-sdk",
        "held_turns": len(TURNS.turns),
        "sessions": SESSIONS,
        "conversations": len(CONVS),
        "busy": sum(1 for c in CONVS if c.busy),
        "effort": DEFAULT_EFFORT or "cli",
        # Nothing of one request is kept for the next.  A turn whose tool
        # calls are out with the caller is held all the same.
        "stateless": not SESSIONS,
        "hardened": not MOCK and HARDENED and not OBSERVED.foreign_tools,
        **OBSERVED.health(),
        **({"mock_running": len(MOCK_SLEEPING)} if MOCK else {}),
    })


def is_loopback(host):
    """True if host names only the loopback interface ("localhost" or a
    loopback literal).  Anything else, the empty string (every interface)
    included, is not."""
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.strip("[]")).is_loopback
    except ValueError:
        return False


@web.middleware
async def browser_guard(request, handler):
    """Requests from a web browser are refused.  The gate has no
    authentication, and loopback is no wall against a page in a browser on
    this host: a "simple" cross-site POST (text/plain, no preflight) reached
    /v1/chat/completions and ran a turn on the account, and a page whose
    name was rebound to 127.0.0.1 could read the answers.  So: a request
    carrying Origin, or Sec-Fetch-Site naming another site, is refused; a
    POST must be application/json (which a page cannot send cross-site
    without a preflight the gate never answers); and while the gate is on
    loopback, the Host the client named must be a loopback one."""
    if request.headers.get("Origin") is not None or \
            request.headers.get("Sec-Fetch-Site", "none") not in ("none", "same-origin"):
        return web.json_response({"error": {"message": "requests from a web page are refused"}},
                                 status=403)
    if is_loopback(HOST):
        h = request.host or ""
        h = h[1:].split("]", 1)[0] if h.startswith("[") else h.rsplit(":", 1)[0]
        if not is_loopback(h):
            return web.json_response({"error": {"message": "Host %r is not this gate's" % h}},
                                     status=403)
    if request.method == "POST" and request.content_type != "application/json":
        return web.json_response({"error": {"message": "Content-Type must be application/json"}},
                                 status=415)
    return await handler(request)


def main():
    logging.basicConfig(
        level=logging.DEBUG if os.environ.get("CLAUDE_GATE_DEBUG") else logging.INFO,
        format="claude-gate: %(levelname)s %(message)s")

    if os.environ.get("ANTHROPIC_API_KEY") and not MOCK \
            and os.environ.get("CLAUDE_GATE_ALLOW_API_KEY") != "1":
        raise SystemExit(
            "claude-gate: ANTHROPIC_API_KEY is set — the CLI would bill the "
            "API instead of your subscription. Unset it (serve-claude-gate.sh "
            "does) or set CLAUDE_GATE_ALLOW_API_KEY=1 to override.")

    # No authentication of its own: the gate is safe only on loopback, so a
    # non-loopback CLAUDE_GATE_HOST is refused, as an API key is above,
    # unless deliberately overridden -- and then said loudly.
    if not is_loopback(HOST):
        if os.environ.get("CLAUDE_GATE_ALLOW_REMOTE") != "1":
            raise SystemExit(
                "claude-gate: CLAUDE_GATE_HOST=%s is not a loopback address, and the "
                "gate has no authentication: anyone who can reach it runs "
                "turns on your Claude subscription. Bind 127.0.0.1 (the default), put an "
                "authenticating proxy in front of it, or set "
                "CLAUDE_GATE_ALLOW_REMOTE=1 to serve it anyway." % (HOST or "(empty: every interface)"))
        log.warning("listening on non-loopback %s with NO authentication "
                    "(CLAUDE_GATE_ALLOW_REMOTE=1): anyone who can reach port %d "
                    "runs turns on this account", HOST or "*", PORT)

    # client_max_size: a long agent session's history passes aiohttp's
    # 1MB default.
    app = web.Application(client_max_size=MAX_BODY, middlewares=[browser_guard])
    app.router.add_post("/v1/chat/completions", chat_completions)
    app.router.add_get("/v1/models", models)
    app.router.add_get("/health", health)

    async def start_reaper(app):
        app["reaper"] = asyncio.create_task(TURNS.reap_stale())
    app.on_startup.append(start_reaper)

    log.info("listening on http://%s:%d/v1 (%s backend)",
             HOST, PORT, "mock" if MOCK else "claude-agent-sdk")
    # handler_cancellation: a request whose client has gone is cancelled
    # (aiohttp's default since 3.7 is to run it to the end), which is how
    # answer_turn learns of it.
    web.run_app(app, host=HOST, port=PORT, print=None, handler_cancellation=True)


if __name__ == "__main__":
    main()
