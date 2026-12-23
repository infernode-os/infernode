#!/usr/bin/env python3
"""Edge cases of the CLI gateways' protocol, against a gate in mock mode
(claude-gate's CLAUDE_GATE_MOCK=1, or codex-gate on its fake app-server):
campaign T1 in tools/gate-bench/CAMPAIGN.md.

    edge.py claude GATE.py      run claude-gate's cases
    edge.py codex GATE.py FAKE  run codex-gate's, FAKE the fake app-server

Each case starts the gates it needs on ports of its own, so settings
that are read at start (the limits) can be small.  Standard library only.
Prints "ok: ..." per case; exits 1 at the first failure."""

import atexit
import json
import re
import signal
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

KIND = sys.argv[1]
GATE = sys.argv[2]
FAKE = os.path.abspath(sys.argv[3]) if len(sys.argv) > 3 else None
PY = sys.executable
PORT0 = 21600 if KIND == "claude" else 21700
_next = [PORT0]
_procs = []


@atexit.register
def _reap():
    # Whatever way the driver ends (a failed case, an exception, a
    # timeout's SIGTERM), no gate is left holding its port.
    for p in _procs:
        if p.poll() is None:
            p.kill()


signal.signal(signal.SIGTERM, lambda *a: sys.exit(1))


def fail(msg):
    print("FAIL: " + msg, file=sys.stderr)
    for p in _procs:
        p.kill()
    sys.exit(1)


def ok(msg):
    print("ok: " + msg, flush=True)


class Gate:
    def __init__(self, **env):
        self.port = _next[0]
        _next[0] += 1
        self.base = "http://127.0.0.1:%d" % self.port
        e = dict(os.environ)
        self.home = None
        if KIND == "claude":
            e.update(CLAUDE_GATE_MOCK="1", CLAUDE_GATE_PORT=str(self.port))
        else:
            self.home = tempfile.mkdtemp(prefix="cxedge-")
            e.update(CODEX_GATE_PORT=str(self.port),
                     CODEX_GATE_BIN=FAKE, CODEX_GATE_APPSERVER="1",
                     CODEX_GATE_WORKDIR=self.home)
            e.pop("CODEX_GATE_CODEX_HOME", None)
        e.update({k: str(v) for k, v in env.items()})
        self.log = tempfile.NamedTemporaryFile(prefix="gate-edge-", suffix=".log",
                                               delete=False)
        self.proc = subprocess.Popen([PY, GATE], env=e, stdout=self.log,
                                     stdin=subprocess.DEVNULL,
                                     stderr=subprocess.STDOUT)
        _procs.append(self.proc)
        for _ in range(300):
            try:
                self.health()
                time.sleep(0.2)
                if self.proc.poll() is not None:
                    fail("port %d answered, but not this gate (a stale one?): %s"
                         % (self.port, self.logtext()))
                return
            except Exception:
                if self.proc.poll() is not None:
                    break
                time.sleep(0.1)
        fail("gate on :%d did not come up: %s" % (self.port, self.logtext()))

    def logtext(self):
        with open(self.log.name, errors="replace") as f:
            return f.read()[-3000:]

    def health(self):
        with urllib.request.urlopen(self.base + "/health", timeout=2) as r:
            return json.load(r)

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(5)
        except subprocess.TimeoutExpired:
            self.proc.kill()

    def post(self, body, timeout=30, raw=None):
        data = raw if raw is not None else json.dumps(body).encode()
        req = urllib.request.Request(self.base + "/v1/chat/completions", data=data,
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                text = r.read().decode()
                status = r.status
        except urllib.error.HTTPError as e:
            text = e.read().decode()
            status = e.code
        try:
            return status, json.loads(text)
        except ValueError:
            return status, text

    def running(self):
        """Turns working or held, from /health."""
        h = self.health()
        return h.get("mock_running", 0) + h.get("held_turns", 0)

    def hangup(self, body, after):
        """Send a request and close the connection after `after` seconds,
        as a client that gave up does."""
        data = json.dumps(body).encode()
        s = socket.create_connection(("127.0.0.1", self.port))
        s.sendall(b"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                  b"Content-Type: application/json\r\nContent-Length: %d\r\n\r\n"
                  % len(data) + data)
        time.sleep(after)
        s.close()

    def wait_health(self, pred, secs, what):
        end = time.time() + secs
        h = None
        while time.time() < end:
            h = self.health()
            if pred(h):
                return h
            time.sleep(0.2)
        fail("%s (health %s)" % (what, h))


def content(r):
    status, body = r
    if status != 200 or not isinstance(body, dict):
        fail("expected 200, got %s %s" % (status, body))
    return body["choices"][0]["message"]["content"]


def sys_(s):
    return {"role": "system", "content": s}


def user(s):
    return {"role": "user", "content": s}


def asst(s):
    return {"role": "assistant", "content": s}


TOOLS = [{"type": "function", "function": {
    "name": "geo", "description": "d",
    "parameters": {"type": "object", "properties": {"q": {"type": "string"}}}}}]


def req(msgs, **kw):
    b = {"model": "sonnet" if KIND == "claude" else "gpt-5", "messages": msgs}
    b.update(kw)
    return b


def fresh(reply):
    """True if a reply came from a session given the whole history."""
    return "conversation_history" in reply or "HISTORY" in reply


# The mocks' words for "take a while" and "call a tool".
SLOW = "MOCK_SLEEP 30" if KIND == "claude" else "HANG"


def toolcall_prompt(q):
    if KIND == "claude":
        return 'MOCK_TOOL_CALL geo {"q":"%s"}' % q
    return 'CALL geo {"q":"%s"}' % q


def calls_prompt(*qs):
    word = "MOCK_TOOL_CALLS" if KIND == "claude" else "CALLS"
    return word + " " + " ;; ".join('geo {"q":"%s"}' % q for q in qs)


ERRMARK = "(is_error)" if KIND == "claude" else "success=False"


def result_word(r):
    return "TOOL_RESULT_WAS: " if KIND == "claude" else "RESULT "


# ── cases ──────────────────────────────────────────────────────────

def t_malformed(g):
    cases = [
        (b"not json", "not JSON"),
        (b"[]", "array body"),
        (b'"x"', "string body"),
        (json.dumps({"messages": "hi"}).encode(), "messages a string"),
        (json.dumps({"messages": []}).encode(), "no messages"),
        (json.dumps({"messages": [1, 2]}).encode(), "messages not objects"),
        (json.dumps({"messages": [{"content": "x"}]}).encode(), "no role"),
        (json.dumps({"messages": [user("x")], "tools": "geo"}).encode(), "tools a string"),
        (json.dumps({"messages": [user("x")], "tools": [1]}).encode(), "tools not objects"),
        (json.dumps({"messages": [user("x")], "model": 5}).encode(), "model a number"),
        (json.dumps({"messages": [user("x")], "reasoning_effort": 5}).encode(),
         "effort a number"),
        (json.dumps({"messages": [{"role": "assistant", "content": "x",
                                   "tool_calls": ["bad"]}, user("y")]}).encode(),
         "tool_calls not objects"),
        (json.dumps({"messages": [sys_("only a system prompt")]}).encode(),
         "system prompt alone"),
    ]
    for raw, what in cases:
        status, body = g.post(None, raw=raw)
        if what == "effort a number":
            # Not malformed: an effort that is no effort is ignored.
            if status != 200:
                fail("malformed: %s answered %s %s" % (what, status, body))
            continue
        if not (400 <= status < 500):
            fail("malformed: %s answered %s %s" % (what, status, body))
        if not isinstance(body, dict) or "error" not in body:
            fail("malformed: %s: no error object (%s)" % (what, body))
    if content(g.post(req([user("still here")]))) != "MOCK_REPLY: still here" \
            and KIND == "claude":
        fail("malformed: the gate did not answer after them")
    ok("13 malformed bodies refused with 4xx and an error; the gate answers after")


def t_content_parts(g):
    parts = [{"type": "text", "text": "par"}, {"type": "text", "text": "ts"}]
    r = content(g.post(req([sys_("CP"), {"role": "user", "content": parts}])))
    if "parts" not in r:
        fail("content parts: text lost (%s)" % r)
    r2 = content(g.post(req([sys_("CP"), {"role": "user", "content": parts},
                             asst(r), {"role": "user", "content": [
                                 {"type": "text", "text": "more"}]}])))
    if "more" not in r2 or fresh(r2):
        fail("content parts: continuation not kept (%s)" % r2)
    ok("OpenAI content parts read as text, and continued")


def t_odd_content(g):
    big = "x" * 300000 + " END"
    r = content(g.post(req([sys_("BIG"), user(big)]), timeout=60))
    if "END" not in r[-100:]:
        fail("300KB message: %s" % r[-80:])
    odd = "emoji \U0001F680 nul \x00 cr \r tab \t rtl ‮ quote \" back \\ end"
    r = content(g.post(req([sys_("ODD"), user(odd)])))
    if "end" not in r:
        fail("odd characters: %r" % r)
    r2 = content(g.post(req([sys_("ODD"), user(odd), asst(r), user("next")])))
    if fresh(r2) or "next" not in r2:
        fail("odd characters: not continued (%r)" % r2)
    ok("a 300KB message, and NUL, CR, RTL, emoji and quotes, answered and continued")


def t_hangup(g):
    before = g.health()["conversations"]
    held = g.health()["held_turns"]
    t0 = time.time()
    g.hangup(req([sys_("HU"), user(SLOW)]), 1.0)
    h = g.wait_health(lambda h: h.get("busy", 0) <= held and h.get("mock_running", 0) == 0
                      and h.get("held_turns", 0) == held, 5,
                      "hang-up: the turn ran on or the conversation stayed busy")
    if h["conversations"] > before:
        fail("hang-up: the abandoned conversation was kept (%s)" % h)
    r = content(g.post(req([sys_("HU"), user("after")])))
    if "after" not in r:
        fail("hang-up: next request %s" % r)
    ok("a client hanging up mid-turn stops the turn and frees its conversation "
       "(%.1fs)" % (time.time() - t0))


def t_hangup_continuation(g):
    """A kept conversation, continued, and the client hangs up: the
    conversation goes (it holds a turn the client never saw), the next
    request starts afresh and is answered."""
    r = content(g.post(req([sys_("HC"), user("one")])))
    g.hangup(req([sys_("HC"), user("one"), asst(r), user(SLOW)]), 1.0)
    held = g.health()["held_turns"]
    g.wait_health(lambda h: h.get("busy", 0) <= held and h.get("mock_running", 0) == 0, 5,
                  "hang-up in a continuation: still busy")
    r2 = content(g.post(req([sys_("HC"), user("one"), asst(r), user("two")])))
    if not fresh(r2):
        fail("hang-up in a continuation: the abandoned session was continued (%s)" % r2)
    ok("a hang-up in a continued conversation closes it; the retry replays")


def t_hangup_held(g):
    """The client takes the tool calls and never sends results: the held
    turn is reaped after the hold timeout (set to 2s here)."""
    st, b = g.post(req([sys_("HH"), user(toolcall_prompt("x"))], tools=TOOLS))
    if st != 200 or b["choices"][0]["finish_reason"] != "tool_calls":
        fail("held: no tool call (%s %s)" % (st, b))
    if g.health()["held_turns"] != 1:
        fail("held: not held")
    g.wait_health(lambda h: h["held_turns"] == 0 and h.get("busy", 0) == 0, 10,
                  "held: a turn abandoned with its tool calls was not reaped")
    ok("a turn whose tool results never come is reaped after the hold timeout")


def t_stream(g):
    msgs = [sys_("ST"), user("s1")]
    st, body = g.post(req(msgs, stream=True))
    if st != 200 or "data: [DONE]" not in body:
        fail("stream: %s %s" % (st, body))
    chunk = json.loads(body.split("data: ", 2)[1].split("\n")[0])
    r = chunk["choices"][0]["delta"]["content"]
    st, body = g.post(req(msgs + [asst(r), user("s2")], stream=True))
    if "s2" not in body or "conversation_history" in body:
        fail("stream: continuation not kept (%s)" % body)
    st, body = g.post(req([sys_("ST2"), user(toolcall_prompt("s"))], tools=TOOLS,
                          stream=True))
    if '"tool_calls"' not in body or '"finish_reason": "tool_calls"' not in body:
        fail("stream: tool calls not streamed (%s)" % body)
    ok("streamed answers continue a kept conversation; tool calls stream")


def t_multi_tools(g):
    """Two tool round trips in one turn, then the conversation goes on."""
    held = g.health()["held_turns"]
    msgs = [sys_("MT"), user(toolcall_prompt("a"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    tc = b["choices"][0]["message"]["tool_calls"]
    msgs += [{"role": "assistant", "content": "", "tool_calls": tc},
             {"role": "tool", "tool_call_id": tc[0]["id"], "content": "A1"}]
    r = content(g.post(req(msgs, tools=TOOLS)))
    if "A1" not in r:
        fail("tool: result lost (%s)" % r)
    msgs += [asst(r), user(toolcall_prompt("b"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    if b["choices"][0]["finish_reason"] != "tool_calls":
        fail("tool: second call not made (%s)" % b)
    tc = b["choices"][0]["message"]["tool_calls"]
    msgs += [{"role": "assistant", "content": "", "tool_calls": tc},
             {"role": "tool", "tool_call_id": tc[0]["id"], "content": "Error: B failed"}]
    r = content(g.post(req(msgs, tools=TOOLS)))
    if "B failed" not in r:
        fail("tool: error result lost (%s)" % r)
    msgs += [asst(r), user("done")]
    r = content(g.post(req(msgs, tools=TOOLS)))
    if fresh(r):
        fail("tool: conversation not kept after two round trips (%s)" % r)
    h = g.health()
    if h["held_turns"] != held:
        fail("tool: a turn left held (%s)" % h)
    ok("two tool round trips (one an error) in a kept conversation, then on")


def t_calls_in_one(g):
    """Two calls in one model response, their results sent back in
    one request in the other order; then a response of two calls answered
    with one result alone, the other refused rather than waited for."""
    h0 = g.health()
    held, busy = h0["held_turns"], h0.get("busy", 0)
    msgs = [sys_("C2"), user(calls_prompt("x", "y"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    tc = (b.get("choices") or [{}])[0].get("message", {}).get("tool_calls") or []
    if len(tc) != 2:
        fail("two calls in one response: %d made (%s)" % (len(tc), b))
    msgs += [{"role": "assistant", "content": "", "tool_calls": tc},
             {"role": "tool", "tool_call_id": tc[1]["id"], "content": "Y1"},
             {"role": "tool", "tool_call_id": tc[0]["id"], "content": "X1"}]
    r = content(g.post(req(msgs, tools=TOOLS)))
    if not re.search(r"X1\b.*\|.*Y1\b", r) or ERRMARK in r:
        fail("two results in the other order: %s" % r)
    msgs += [asst(r), user(calls_prompt("p", "q"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    tc = (b.get("choices") or [{}])[0].get("message", {}).get("tool_calls") or []
    if len(tc) != 2:
        fail("two calls again: %d made (%s)" % (len(tc), b))
    msgs += [{"role": "assistant", "content": "", "tool_calls": tc},
             {"role": "tool", "tool_call_id": tc[0]["id"], "content": "P1"}]
    t0 = time.time()
    st, b = g.post(req(msgs, tools=TOOLS), timeout=30)
    r = content((st, b))
    if not re.search(r"P1\b.*\|.*no result was given", r) or ERRMARK not in r:
        fail("one result of two: %s %s" % (st, str(b)[:300]))
    if time.time() - t0 > 10:
        fail("one result of two: answered only after %.0fs" % (time.time() - t0))
    h = g.health()
    if h["held_turns"] != held or h.get("busy", 0) != busy:
        fail("calls in one response: left %s" % h)
    ok("two calls in one response answered in either order; one left out refused")


def t_rewritten_history(g):
    """llmsrv compacts a long turn's history between two of its tool calls:
    the results come with a history the held turn was not given.  It is
    answered from the new one (the CLI's session still had all of the old),
    and the old turn is not left held.  Unchanged, the turn goes on."""
    held = g.health()["held_turns"]
    calls = lambda b: b["choices"][0]["message"]["tool_calls"]
    msgs = [sys_("RW"), user("early " + "x" * 50), asst("noted"), user(toolcall_prompt("rw1"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    step = [{"role": "assistant", "content": "", "tool_calls": calls(b)},
            {"role": "tool", "tool_call_id": calls(b)[0]["id"], "content": "RW1"}]
    r = content(g.post(req(msgs + step, tools=TOOLS)))
    if "RW1" not in r or fresh(r):
        fail("an unchanged history: the held turn not continued (%r)" % r)
    st, b = g.post(req(msgs, tools=TOOLS))
    step = [{"role": "assistant", "content": "", "tool_calls": calls(b)},
            {"role": "tool", "tool_call_id": calls(b)[0]["id"], "content": "RW2"}]
    was = g.logtext().count("history was rewritten")
    st, b = g.post(req([sys_("RW"), user("SUMMARY of it"), *step], tools=TOOLS))
    if st != 200:
        fail("a rewritten history: %s %s" % (st, b))
    if g.logtext().count("history was rewritten") != was + 1:
        fail("a rewritten history: the held turn was continued (%s)" % b)
    g.wait_health(lambda h: h["held_turns"] <= held + 1, 5, "a rewritten history: the old turn stayed held")
    ok("results sent with a compacted history are answered from it, not the held turn")


def t_duplicate_result(g):
    """llmsrv retries a continuation whose answer it lost: the second copy
    finds no held turn and is answered by a replay, not an error."""
    held = g.health()["held_turns"]
    msgs = [sys_("DR"), user(toolcall_prompt("d"))]
    st, b = g.post(req(msgs, tools=TOOLS))
    tc = b["choices"][0]["message"]["tool_calls"]
    msgs += [{"role": "assistant", "content": "", "tool_calls": tc},
             {"role": "tool", "tool_call_id": tc[0]["id"], "content": "D1"}]
    r1 = content(g.post(req(msgs, tools=TOOLS)))
    st, b2 = g.post(req(msgs, tools=TOOLS))
    if st != 200:
        fail("duplicate result: %s %s" % (st, b2))
    st, b3 = g.post(req([sys_("DR"), user("x"),
                         {"role": "tool", "tool_call_id": "call_never", "content": "?"}],
                        tools=TOOLS))
    if st != 200:
        fail("unknown tool_call_id: %s %s" % (st, b3))
    # (The mock's replay asks for the tool again, as its prompt says to,
    # so a turn may be held now: what matters is that both were answered.)
    ok("a repeated or unknown tool result is answered by a replay")


def t_race(g):
    """Two requests that continue one conversation at once: one continues
    it, the other starts afresh; both are answered with their own text."""
    r = content(g.post(req([sys_("RC"), user("base")])))
    out = {}

    def go(word):
        out[word] = content(g.post(req([sys_("RC"), user("base"), asst(r), user(word)])))
    ts = [threading.Thread(target=go, args=(w,)) for w in ("left", "right")]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    if "left" not in out.get("left", "") or "right" not in out.get("right", ""):
        fail("race: answers crossed (%s)" % out)
    kept = [w for w in out if not fresh(out[w])]
    if len(kept) != 1:
        fail("race: %d continued the one conversation (%s)" % (len(kept), out))
    ok("two requests continuing one conversation at once: one continues, one replays")


def t_parallel():
    """Eight conversations at once, three turns each, none crossing, on a
    gate of their own (the limit is eight)."""
    g = Gate()
    errs = []

    def conv(i):
        try:
            msgs = [sys_("PAR"), user("c%d-t0" % i)]
            for t in range(3):
                r = content(g.post(req(msgs)))
                if "c%d-t%d" % (i, t) not in r:
                    errs.append("conv %d turn %d got %s" % (i, t, r))
                    return
                if t > 0 and fresh(r):
                    errs.append("conv %d turn %d replayed" % (i, t))
                msgs += [asst(r), user("c%d-t%d" % (i, t + 1))]
        except SystemExit:
            errs.append("conv %d failed" % i)
    ts = [threading.Thread(target=conv, args=(i,)) for i in range(8)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    g.stop()
    if errs:
        fail("parallel: " + "; ".join(errs))
    ok("eight conversations at once, three turns each, each kept and none crossed")


def t_limits_max():
    var = "CLAUDE_GATE_SESSION_MAX" if KIND == "claude" else "CODEX_GATE_THREAD_MAX"
    g = Gate(**{var: 2})
    firsts = []
    for i in range(4):
        msgs = [sys_("MAX"), user("m%d" % i)]
        firsts.append((msgs, content(g.post(req(msgs)))))
    h = g.health()
    if h["conversations"] > 2:
        fail("max: %d conversations kept past a limit of 2" % h["conversations"])
    msgs, r = firsts[0]
    r0 = content(g.post(req(msgs + [asst(r), user("again")])))
    if not fresh(r0) or "again" not in r0:
        fail("max: an evicted conversation was not replayed (%s)" % r0)
    msgs, r = firsts[3]
    r3 = content(g.post(req(msgs + [asst(r), user("again")])))
    if fresh(r3):
        fail("max: the newest conversation was evicted (%s)" % r3)
    g.stop()
    ok("the conversation limit evicts the least recently used; an evicted one replays")


def t_limits_idle():
    var = "CLAUDE_GATE_SESSION_IDLE" if KIND == "claude" else "CODEX_GATE_THREAD_IDLE"
    g = Gate(**{var: 1})
    msgs = [sys_("IDLE"), user("i0")]
    r = content(g.post(req(msgs)))
    g.wait_health(lambda h: h["conversations"] == 0, 8,
                  "idle: a conversation outlived the idle limit")
    r2 = content(g.post(req(msgs + [asst(r), user("i1")])))
    if not fresh(r2):
        fail("idle: a closed conversation was continued (%s)" % r2)
    g.stop()
    ok("a conversation idle past its limit is closed, and its next request replays")


def t_hold_timeout():
    var = "CLAUDE_GATE_HOLD_TIMEOUT" if KIND == "claude" else "CODEX_GATE_HOLD_TIMEOUT"
    g = Gate(**{var: 2})
    t_hangup_held(g)
    g.stop()


def t_sessionless_hangup():
    if KIND == "codex":
        return t_exec_hangup()
    g = Gate(CLAUDE_GATE_SESSIONS=0)
    g.hangup(req([user(SLOW)]), 1.0)
    g.wait_health(lambda h: h.get("mock_running", 0) == 0 and h["held_turns"] == 0, 5,
                  "sessionless hang-up: the turn ran on")
    if "MOCK_REPLY" not in content(g.post(req([user("after")]))):
        fail("sessionless hang-up: no answer after")
    g.stop()
    ok("with sessions off, a hang-up stops the turn too")


def t_exec_hangup():
    """codex-gate's exec mode: a client that hangs up has its codex exec
    killed, not left to run for nobody until CODEX_GATE_TIMEOUT."""
    d = tempfile.mkdtemp(prefix="cxexec-")
    pidf = os.path.join(d, "pid")
    fake = os.path.join(d, "codex")
    with open(fake, "w") as f:
        f.write("#!/bin/sh\n[ \"$1\" = --version ] && { echo 'codex-cli 0.0.0'; exit 0; }\n"
                "[ \"$1\" = login ] && { echo 'Logged in using ChatGPT'; exit 0; }\n"
                "[ \"$1\" = exec ] || exit 0\n"
                "echo $$ > %s\ncat >/dev/null\nexec sleep 60\n" % pidf)
    os.chmod(fake, 0o755)
    g = Gate(CODEX_GATE_APPSERVER="0", CODEX_GATE_BIN=fake, CODEX_GATE_HARDEN="0")
    g.hangup(req([user("slow")]), 1.5)
    try:
        pid = int(open(pidf).read())
    except (OSError, ValueError):
        fail("exec hang-up: the fake codex did not start: " + g.logtext())
    end = time.time() + 5
    while time.time() < end:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        fail("exec hang-up: codex exec still running after its client went")
    g.stop()
    ok("exec mode: a client hanging up has its codex exec killed")


def t_big_body(g):
    """A history past aiohttp's 1MB default body limit."""
    msgs = [sys_("BB")]
    for i in range(12):
        msgs += [user("u%d " % i + "y" * 200000), asst("a%d" % i)]
    msgs.append(user("last"))
    st, body = g.post(req(msgs), timeout=60)
    if st != 200:
        fail("a 2.4MB history: %s %s" % (st, str(body)[:200]))
    ok("a 2.4MB history is accepted")


def t_browser(g):
    """A page in a browser on this host reaches loopback: a cross-site
    "simple" POST needs no preflight, and a name rebound to 127.0.0.1
    makes the page same-origin with the gate.  Neither may run a turn."""
    import http.client
    body = json.dumps(req([user("from a page")])).encode()

    def ask(method, path, headers, data=None):
        c = http.client.HTTPConnection("127.0.0.1", g.port, timeout=30)
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        for k, v in headers.items():
            c.putheader(k, v)
        if data is not None:
            c.putheader("Content-Length", str(len(data)))
        c.endheaders(data)
        r = c.getresponse()
        out = r.status, r.read().decode(errors="replace")
        c.close()
        return out

    here = "127.0.0.1:%d" % g.port
    refused = [
        ("POST", {"Host": here, "Content-Type": "text/plain"}, 415, "a text/plain POST"),
        ("POST", {"Host": here}, 415, "a POST with no Content-Type"),
        ("POST", {"Host": here, "Content-Type": "application/x-www-form-urlencoded"}, 415,
         "a form POST"),
        ("POST", {"Host": here, "Content-Type": "application/json",
                  "Origin": "http://evil.example"}, 403, "a POST with an Origin"),
        ("POST", {"Host": here, "Content-Type": "application/json", "Origin": "null"}, 403,
         "a POST with Origin null"),
        ("POST", {"Host": here, "Content-Type": "application/json",
                  "Sec-Fetch-Site": "cross-site"}, 403, "Sec-Fetch-Site cross-site"),
        ("POST", {"Host": "evil.example:%d" % g.port, "Content-Type": "application/json"},
         403, "a rebound Host"),
        ("POST", {"Host": "127.0.0.1.evil.example", "Content-Type": "application/json"},
         403, "a Host that only begins like loopback"),
        ("GET", {"Host": "evil.example"}, 403, "/health read under a rebound Host"),
        ("GET", {"Host": here, "Origin": "http://evil.example"}, 403,
         "/health read with an Origin"),
    ]
    for method, hdrs, want, what in refused:
        path = "/health" if method == "GET" else "/v1/chat/completions"
        st, text = ask(method, path, hdrs, body if method == "POST" else None)
        if st != want:
            fail("browser: %s answered %s (wanted %s): %s" % (what, st, want, text[:200]))
        if "MOCK_REPLY" in text or "ECHO" in text:
            fail("browser: %s ran a turn: %s" % (what, text[:200]))
    for host in ("localhost:%d" % g.port, "127.0.0.1:%d" % g.port, "[::1]:%d" % g.port,
                 "localhost"):
        st, text = ask("POST", "/v1/chat/completions",
                       {"Host": host, "Content-Type": "application/json; charset=utf-8",
                        "Sec-Fetch-Site": "none"}, body)
        if st != 200:
            fail("browser: a loopback client naming Host %s refused: %s %s" % (host, st, text[:200]))
    ok("%d requests a web page can make refused; loopback clients still answered" % len(refused))


def main():
    g = Gate(**({"CLAUDE_GATE_HOLD_TIMEOUT": 600} if KIND == "claude" else {}))
    for case in (t_browser, t_malformed, t_content_parts, t_odd_content, t_big_body, t_stream,
                 t_multi_tools,
                 t_calls_in_one,
                 *([t_rewritten_history] if KIND == "claude" else []),
                 t_duplicate_result, t_race, t_hangup,
                 t_hangup_continuation):
        case(g)
    if g.proc.poll() is not None:
        fail("the gate exited: " + g.logtext())
    if "Traceback" in g.logtext():
        fail("the gate logged a traceback:\n" + g.logtext())
    g.stop()
    t_parallel()
    t_limits_max()
    t_limits_idle()
    t_hold_timeout()
    t_sessionless_hangup()
    for p in _procs:
        if p.poll() is None:
            p.kill()


if __name__ == "__main__":
    main()
