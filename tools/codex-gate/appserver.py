# appserver.py — codex-gate over `codex app-server` (CODEX_GATE_APPSERVER=1).
#
# Experimental.  The default codex-gate runs one `codex exec` per request:
# the transcript replayed as text into a new CLI each time, the caller's
# tools described in the prompt and asked for in a JSON reply.  Measured,
# none of its input was read from the prompt cache, and every tool step
# started a process and sent the whole conversation again.
#
# Here one `codex app-server` serves the gate.  Each conversation is an
# ephemeral thread (held in memory, no session files), started with the
# caller's system prompt as its base instructions and the caller's tools as
# dynamic tools, which Codex calls by asking the client (item/tool/call).
# Such a request is answered only when llmsrv sends the tool's result on
# the next HTTP request, so a turn's tool loop stays in one thread, as
# claude-gate holds its turns.  A request that continues a conversation --
# the messages its thread answered last, its answer, then the user's next
# -- is sent only the new text.  Anything else starts a new thread with the
# history replayed.

import asyncio
import hashlib
import json
import logging
import os
import time
import uuid

log = logging.getLogger("codex-gate")

IDLE = float(os.environ.get("CODEX_GATE_THREAD_IDLE", "900"))
# A turn held for its tool results, which never came: the caller has gone.
HOLD = float(os.environ.get("CODEX_GATE_HOLD_TIMEOUT", str(IDLE)))
MAXCONVS = int(os.environ.get("CODEX_GATE_THREAD_MAX", "16"))
FLUSH_WAIT = 0.5        # seconds a batch of calls waits for its usage note
NEUTRAL_SYSTEM = "You are a helpful assistant."

# The thread's own environment (a read-only sandbox in an empty directory)
# is described to the model by Codex.  Without this, the model took that for
# the caller's: asked to write a file, it said "the filesystem is read-only"
# and never called the caller's write tool.  exec mode has the same contract
# in ADAPTER_INSTRUCTIONS.
ADAPTER_INSTRUCTIONS = (
    "You serve a caller through a protocol adapter. The function tools you "
    "are given are the caller's: they run on the caller's machine and act on "
    "its files, not on this environment. This environment's sandbox, working "
    "directory and filesystem are not the caller's: never conclude from them "
    "that a caller path is missing, unwritable or read-only. When the user "
    "asks for something a tool can do (read, list or write a file, run a "
    "command), call the tool and report what it returns."
)


class AppServerError(Exception):
    """kind: the app-server's codexErrorInfo for a failed turn, if any."""

    def __init__(self, msg, kind=None):
        super().__init__(msg)
        self.kind = kind


def msghash(m):
    calls = [((tc.get("function") or {}).get("name"),
              (tc.get("function") or {}).get("arguments"))
             for tc in m.get("tool_calls") or []]
    c = m.get("content")
    if not isinstance(c, str):
        c = json.dumps(c, sort_keys=True)
    raw = json.dumps([m.get("role"), c, calls, m.get("tool_call_id")])
    return hashlib.sha256(raw.encode()).hexdigest()


def signature(model, system_prompt, tooldefs):
    raw = json.dumps([model, system_prompt, tooldefs], sort_keys=True)
    return hashlib.sha256(raw.encode()).hexdigest()


class Usage:
    def __init__(self):
        self.calls = 0
        self.input = 0
        self.cached = 0
        self.output = 0
        self.reasoning = 0
        self.context = 0

    def add(self, last):
        i = int(last.get("inputTokens") or 0)
        c = int(last.get("cachedInputTokens") or 0)
        self.calls += 1
        self.input += i
        self.cached += c
        self.output += int(last.get("outputTokens") or 0)
        self.reasoning += int(last.get("reasoningOutputTokens") or 0)
        self.context = i

    def openai(self):
        return {
            "prompt_tokens": self.context,
            "completion_tokens": self.output,
            "total_tokens": self.context + self.output,
            "prompt_tokens_details": {"cached_tokens": self.cached},
            "gate": {
                "api_calls": self.calls,
                "input_tokens": self.input - self.cached,
                "cache_read_input_tokens": self.cached,
                "output_tokens": self.output,
                "reasoning_output_tokens": self.reasoning,
            },
        }


class Turn:
    """One user turn on a thread: the HTTP requests it answers take events
    from it -- ("tool_calls", [(name, args, id)], text, usage),
    ("final", text, usage) or ("error", message)."""

    def __init__(self, conv):
        self.conv = conv
        self.events = asyncio.Queue()
        self.batch = []
        self.text = ""
        self.usage = Usage()
        self.flusher = None
        self.id = None

    def take(self):
        u, self.usage = self.usage, Usage()
        t, self.text = self.text, ""
        return t, u.openai()

    def flush(self):
        if self.flusher is not None:
            self.flusher.cancel()
            self.flusher = None
        if self.batch:
            calls, self.batch = self.batch, []
            text, usage = self.take()
            self.events.put_nowait(("tool_calls", calls, text, usage))

    def call(self, call_id, name, args):
        self.batch.append((name, args, call_id))
        # The usage note that ends a model response normally comes after
        # its calls and flushes them; this is in case it does not.
        if self.flusher is None:
            self.flusher = asyncio.get_running_loop().call_later(
                FLUSH_WAIT, self.flush)


class Conversation:
    def __init__(self, server, thread_id, sig):
        self.server = server
        self.thread = thread_id
        self.sig = sig
        self.prefix = None
        self.answer = None
        self.busy = True
        self.held = False           # its turn's tool calls are with the caller
        self.turn = None
        self.last_used = time.monotonic()

    def continues(self, sig, hashes, history):
        if self.busy or self.prefix is None or sig != self.sig:
            return None
        n = len(self.prefix)
        if len(hashes) < n + 2 or hashes[:n] != self.prefix:
            return None
        if history[n].get("role") != "assistant" or history[n].get("tool_calls"):
            return None
        # The answer must be this thread's: two conversations that began
        # alike have the same prefix, and only the answers tell them apart.
        if textof(history[n].get("content")) != self.answer:
            return None
        rest = history[n + 1:]
        if not all(m.get("role") == "user" for m in rest):
            return None
        return rest


class AppServer:
    """One `codex app-server` child, spoken to in JSON-RPC over stdio."""

    def __init__(self, argv, env, cwd):
        self.argv = argv
        self.env = env
        self.cwd = cwd
        self.proc = None
        self.next_id = 0
        self.pending = {}
        self.convs = {}           # thread id -> Conversation
        self.calls = {}           # tool call id -> (Conversation, rpc id)
        self.lock = asyncio.Lock()
        self.dead = False         # its output ended: gone, reaped or not

    async def ensure(self):
        async with self.lock:
            if self.proc is not None and self.proc.returncode is None \
                    and not self.dead:
                return
            self.dead = False
            self.convs.clear()
            self.calls.clear()
            log.info("starting %s", " ".join(self.argv))
            self.proc = await asyncio.create_subprocess_exec(
                *self.argv, cwd=self.cwd, env=self.env,
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE, limit=1 << 26)
            asyncio.create_task(self.read(self.proc))
            asyncio.create_task(self.drain(self.proc))
            await self.request("initialize", {
                "clientInfo": {"name": "infernode-codex-gate", "version": "1"},
                "capabilities": {"experimentalApi": True}})
            self.send({"method": "initialized"})

    def send(self, obj):
        self.proc.stdin.write((json.dumps(obj) + "\n").encode())

    async def request(self, method, params):
        self.next_id += 1
        rid = self.next_id
        fut = asyncio.get_running_loop().create_future()
        self.pending[rid] = fut
        self.send({"id": rid, "method": method, "params": params})
        msg = await fut
        if "error" in msg:
            e = msg["error"]
            raise AppServerError(e.get("message") if isinstance(e, dict) else str(e))
        return msg.get("result") or {}

    async def drain(self, proc):
        while True:
            line = await proc.stderr.readline()
            if not line:
                return
            log.debug("app-server: %s", line.decode("utf-8", "replace").rstrip())

    async def read(self, proc):
        while True:
            line = await proc.stdout.readline()
            if not line:
                break
            try:
                msg = json.loads(line)
            except ValueError:
                continue
            try:
                self.dispatch(msg)
            except Exception:                       # noqa: BLE001
                log.exception("app-server message %s", line[:200])
        # Its output has ended: it is gone, though asyncio sets returncode
        # only once it is waited for.  ensure() starts another, and the
        # threads it held are gone with it.
        if self.proc is proc:
            self.dead = True
        try:
            await asyncio.wait_for(proc.wait(), 5)
        except asyncio.TimeoutError:
            pass
        log.warning("app-server exited (rc=%s)", proc.returncode)
        for fut in self.pending.values():
            if not fut.done():
                fut.set_result({"error": {"message": "codex app-server exited"}})
        self.pending.clear()
        for conv in list(self.convs.values()):
            if conv.turn is not None:
                conv.turn.events.put_nowait(("error", "codex app-server exited"))
        if self.proc is proc:
            self.convs.clear()
            self.calls.clear()

    def dispatch(self, msg):
        if "id" in msg and "method" in msg:
            self.server_request(msg)
        elif "id" in msg:
            fut = self.pending.pop(msg["id"], None)
            if fut is not None and not fut.done():
                fut.set_result(msg)
        else:
            self.notification(msg.get("method"), msg.get("params") or {})

    def server_request(self, msg):
        method = msg["method"]
        p = msg.get("params") or {}
        conv = self.convs.get(p.get("threadId"))
        if method == "item/tool/call" and conv is not None and conv.turn is not None:
            cid = p.get("callId") or ("call_" + uuid.uuid4().hex[:16])
            args = p.get("arguments")
            if not isinstance(args, dict):
                args = {}
            self.calls[cid] = (conv, msg["id"])
            conv.turn.call(cid, p.get("tool") or "", args)
            return
        # Approvals and anything else: no.  Native tools are disabled; a
        # request for one is refused rather than left waiting.
        log.warning("refusing app-server request %s", method)
        self.send({"id": msg["id"], "error": {"code": -32000,
                                              "message": "not permitted by codex-gate"}})

    def notification(self, method, p):
        conv = self.convs.get(p.get("threadId"))
        if conv is None or conv.turn is None:
            return
        turn = conv.turn
        if method == "thread/tokenUsage/updated":
            last = (p.get("tokenUsage") or {}).get("last") or {}
            turn.usage.add(last)
            turn.flush()
        elif method == "item/completed":
            item = p.get("item") or {}
            if item.get("type") == "agentMessage" and item.get("text"):
                turn.text += ("\n\n" if turn.text else "") + item["text"]
        elif method == "turn/completed":
            t = p.get("turn") or {}
            turn.flush()
            if t.get("status") == "completed":
                text, usage = turn.take()
                turn.events.put_nowait(("final", text, usage))
            else:
                err = t.get("error") or {}
                info = None
                if isinstance(err, dict):
                    # codexErrorInfo: "unauthorized", {"httpConnectionFailed":
                    # {...}}, ...: the kind, as its one key or itself.
                    info = err.get("codexErrorInfo")
                    if isinstance(info, dict):
                        info = next(iter(info), None)
                    err = err.get("message") or json.dumps(err)
                turn.events.put_nowait(("error", err or "turn %s" % t.get("status"), info))

    def answer(self, call_id, content, ok):
        hit = self.calls.pop(call_id, None)
        if hit is None:
            return None
        conv, rid = hit
        self.send({"id": rid, "result": {
            "success": bool(ok),
            "contentItems": [{"type": "inputText", "text": content}]}})
        return conv

    def make_room(self, reap=False):
        """Before a new thread, or (reap) on the gate's sweep: held turns
        abandoned, threads idle past IDLE, and the least recently used past
        MAXCONVS go."""
        now = time.monotonic()
        # A turn whose tool calls went out and never came back: the caller
        # has gone (killed, cancelled, compacted its history).
        for c in list(self.convs.values()):
            if c.busy and c.turn is not None and c.held and now - c.last_used > HOLD:
                log.info("thread %s: held turn abandoned", c.thread)
                self.drop(c)
        idle = sorted((c for c in self.convs.values() if not c.busy),
                      key=lambda c: c.last_used)
        for c in idle:
            if (not reap and len(self.convs) >= MAXCONVS) or now - c.last_used > IDLE:
                self.drop(c)

    def drop(self, conv):
        """Forget a conversation: refuse its outstanding tool calls,
        interrupt its turn if one is running, unsubscribe its thread."""
        if self.convs.pop(conv.thread, None) is None:
            return
        for cid, (c, rid) in list(self.calls.items()):
            if c is conv:
                del self.calls[cid]
                self.send({"id": rid, "result": {
                    "success": False,
                    "contentItems": [{"type": "inputText",
                                      "text": "cancelled by codex-gate"}]}})
        turn, conv.turn = conv.turn, None
        if turn is not None and turn.flusher is not None:
            turn.flusher.cancel()
        asyncio.create_task(self.close_thread(
            conv.thread, turn.id if turn is not None and conv.busy else None))

    async def close_thread(self, thread, turn_id):
        if self.proc is None or self.proc.returncode is not None:
            return
        if turn_id:
            try:
                await self.request("turn/interrupt",
                                   {"threadId": thread, "turnId": turn_id})
            except Exception:                       # noqa: BLE001
                pass
        await self.unsubscribe(thread)

    async def unsubscribe(self, thread):
        try:
            await self.request("thread/unsubscribe", {"threadId": thread})
        except Exception:                           # noqa: BLE001
            pass

    async def start_thread(self, sig, model, system_prompt, tooldefs,
                           sandbox, cwd):
        self.make_room()
        params = {
            "ephemeral": True,
            "cwd": cwd,
            "sandbox": sandbox,
            "approvalPolicy": "never",
            "baseInstructions": system_prompt or NEUTRAL_SYSTEM,
            "developerInstructions": ADAPTER_INSTRUCTIONS,
            "dynamicTools": [{
                "type": "function",
                "name": (td.get("function") or {}).get("name", "tool"),
                "description": (td.get("function") or {}).get("description", ""),
                "inputSchema": (td.get("function") or {}).get("parameters")
                or {"type": "object", "properties": {}},
            } for td in tooldefs],
        }
        if model and model != "default":
            params["model"] = model
        r = await self.request("thread/start", params)
        tid = r["thread"]["id"]
        conv = Conversation(self, tid, sig)
        self.convs[tid] = conv
        return conv

    async def start_turn(self, conv, text, effort=""):
        conv.turn = Turn(conv)
        conv.busy = True
        params = {"threadId": conv.thread,
                  "input": [{"type": "text", "text": text}]}
        if effort:
            params["effort"] = effort
        r = await self.request("turn/start", params)
        conv.turn.id = (r.get("turn") or {}).get("id")
        return conv.turn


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


def textof(content):
    """A message's text, whitespace collapsed: what a continuation's
    assistant message is compared with."""
    return " ".join(plain(content).split())


def settle(conv, event, answered):
    conv.last_used = time.monotonic()
    if event[0] == "final":
        conv.prefix = answered
        conv.answer = textof(event[1])
        conv.busy = False
        conv.turn = None
    elif event[0] == "error":
        conv.busy = False
        conv.server.drop(conv)


async def next_event(conv, timeout):
    """The turn's next event, within timeout seconds.  A caller that hangs
    up, or a turn that runs past its time, ends the turn: an abandoned
    thread would otherwise keep the model working for nobody."""
    turn = conv.turn
    try:
        return await asyncio.wait_for(turn.events.get(), timeout)
    except asyncio.TimeoutError:
        conv.server.drop(conv)
        raise AppServerError("turn exceeded %gs" % timeout)
    except asyncio.CancelledError:
        conv.server.drop(conv)
        raise


async def gate_turn(server, model, system_prompt, history, trailing,
                    tooldefs, render, sandbox, cwd, effort="", timeout=900.0):
    """(content, [(name, args, id)], usage) for one HTTP request."""
    await server.ensure()
    answered = [msghash(m) for m in history + trailing]

    if trailing:
        conv = None
        for tm in trailing:
            content = plain(tm.get("content"))
            ok = not (content.startswith("Error:") or content.startswith("error:"))
            conv = server.answer(tm.get("tool_call_id", ""), content, ok) or conv
        if conv is not None and conv.turn is not None:
            # A request carries every result of the calls it answers; a
            # call of the same turn it leaves out will never be answered,
            # so it is refused rather than waited for.
            for cid, (c, _) in list(server.calls.items()):
                if c is conv:
                    log.warning("tool call %s given no result: refused", cid)
                    server.answer(cid, "Error: no result was given for this call", False)
            conv.last_used = time.monotonic()
            conv.held = False
            event = await next_event(conv, timeout)
            return finish(conv, event, answered)
        log.warning("tool results with no held call: replayed in a new thread")
        history = history + trailing

    sig = signature(model, system_prompt, tooldefs)
    hashes = [msghash(m) for m in history]
    for attempt in (1, 2):
        conv = rest = None
        for c in list(server.convs.values()):
            rest = c.continues(sig, hashes, history)
            if rest is not None:
                conv = c
                break
        try:
            if conv is not None:
                text = "\n\n".join(plain(m.get("content")) for m in rest)
                log.debug("thread %s continued (%d messages kept)", conv.thread,
                          len(conv.prefix))
            else:
                text = render(history)
                if not text:
                    raise AppServerError("no user content in messages")
                conv = await server.start_thread(sig, model, system_prompt, tooldefs,
                                                 sandbox, cwd)
                log.debug("thread %s started (%d messages replayed)", conv.thread,
                          len(history))
            await server.start_turn(conv, text, effort)
            break
        except AppServerError as e:
            if conv is not None:
                conv.busy = False
                server.drop(conv)
            # An app-server that died between requests (killed, crashed,
            # its login gone) took the request with it before the turn
            # began: once, on a new one, with the history replayed.
            if attempt == 2 or "app-server exited" not in str(e):
                raise
            log.warning("app-server gone before the turn began: starting another")
            await server.ensure()
    event = await next_event(conv, timeout)
    return finish(conv, event, answered)


def finish(conv, event, answered):
    settle(conv, event, answered)
    conv.held = event[0] == "tool_calls"
    if event[0] == "error":
        raise AppServerError(event[1], event[2] if len(event) > 2 else None)
    if event[0] == "tool_calls":
        return event[2], event[1], event[3]
    return event[1], [], event[2]
