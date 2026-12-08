#!/usr/bin/env python3
# fake_appserver.py — a scripted stand-in for `codex app-server`, for
# tests/host/codex_gate_test.sh.  It speaks the JSON-RPC the gate uses
# (initialize, thread/start, turn/start, turn/interrupt, thread/unsubscribe;
# item/tool/call back to the client) and logs every message it receives,
# one JSON object a line, to $FAKE_APPSERVER_LOG.
#
# A turn's input text decides what it does:
#   CALL <tool> <json>   ask the client to run the tool, then answer
#                        "RESULT: <text> success=<bool>" with its result
#   CALLS <tool> <json> ;; <tool> <json> ...
#                        ask for each in one model response; once every
#                        result is in, answer with them in the order asked,
#                        "RESULT: <text> success=<bool> | ..."
#   HANG                 nothing until turn/interrupt
#   FAIL                 the turn fails with "boom"
#   UNAUTH               the turn fails as a revoked login does
#                        (codexErrorInfo "unauthorized")
#   DIE                  the process exits
#   anything else        "ECHO: <text> effort=<effort or none>"
# Each model response reports 100 input tokens, 80 of them cached.

import json
import os
import sys

# Run as the gate's CODEX_GATE_BIN, it answers the gate's start-up checks
# too: `--version` and `login status` (a ChatGPT login).
if len(sys.argv) > 1 and sys.argv[1] == "--version":
    print("codex-cli 0.0.0-fake")
    sys.exit(0)
if sys.argv[1:3] == ["login", "status"]:
    print("Logged in using ChatGPT")
    sys.exit(0)
if sys.argv[1:3] == ["features", "list"]:
    sys.exit(0)

LOG = os.environ.get("FAKE_APPSERVER_LOG")
threads = 0
turns = 0
waiting = {}        # our request id -> (thread, turn id, group)
groups = {}         # turn id -> [request ids in order, {id: result}]
next_id = 1000


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def log(obj):
    if LOG:
        with open(LOG, "a") as f:
            f.write(json.dumps(obj) + "\n")


def usage(thread, turn):
    send({"method": "thread/tokenUsage/updated", "params": {
        "threadId": thread, "turnId": turn, "tokenUsage": {
            "last": {"inputTokens": 100, "cachedInputTokens": 80,
                     "outputTokens": 5, "reasoningOutputTokens": 1}}}})


def complete(thread, turn, text=None, status="completed", error=None, info=None):
    if text is not None:
        send({"method": "item/completed", "params": {
            "threadId": thread, "turnId": turn,
            "item": {"type": "agentMessage", "id": "m" + turn, "text": text}}})
        usage(thread, turn)
    t = {"id": turn, "items": [], "status": status}
    if error:
        t["error"] = {"message": error}
        if info:
            t["error"]["codexErrorInfo"] = info
    send({"method": "turn/completed", "params": {"threadId": thread, "turn": t}})


def turn_start(p):
    global turns, next_id
    turns += 1
    thread = p["threadId"]
    turn = "turn-%d" % turns
    text = "".join(i.get("text", "") for i in p.get("input") or [])
    effort = p.get("effort") or "none"
    yield {"turn": {"id": turn, "items": [], "status": "inProgress"}}
    if text.startswith("DIE"):
        sys.exit(3)
    if "HANG" in text:
        return
    if "UNAUTH" in text:
        complete(thread, turn, status="failed", info="unauthorized",
                 error="Your access token could not be refreshed because your "
                       "refresh token was revoked.")
        return
    if "FAIL" in text:
        complete(thread, turn, status="failed", error="boom")
        return
    if "CALLS " in text:
        specs = text.split("CALLS ", 1)[1].split(";;")
    elif "CALL " in text:
        specs = [text.split("CALL ", 1)[1]]
    else:
        specs = []
    if specs:
        ids = []
        for spec in specs:
            name, args = spec.strip().split(" ", 1)
            next_id += 1
            ids.append(next_id)
            waiting[next_id] = (thread, turn)
            send({"id": next_id, "method": "item/tool/call", "params": {
                "threadId": thread, "turnId": turn, "callId": "call_%d" % next_id,
                "tool": name,
                # The call's JSON, and whatever a replayed transcript has after it.
                "arguments": json.JSONDecoder().raw_decode(args.strip())[0]}})
        groups[turn] = [ids, {}]
        usage(thread, turn)
        return
    complete(thread, turn, "ECHO: %s effort=%s" % (text, effort))


for line in sys.stdin:
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    log(msg)
    method = msg.get("method")
    if method is None:
        rid = msg.get("id")
        hit = waiting.pop(rid, None)
        if hit is not None:
            r = msg.get("result") or {}
            text = "".join(i.get("text", "") for i in r.get("contentItems") or [])
            ids, got = groups[hit[1]]
            got[rid] = "RESULT: %s success=%s" % (text, r.get("success"))
            if len(got) == len(ids):
                del groups[hit[1]]
                complete(hit[0], hit[1], " | ".join(got[i] for i in ids))
        continue
    if "id" not in msg:
        continue
    p = msg.get("params") or {}
    if method == "initialize":
        send({"id": msg["id"], "result": {"userAgent": "fake"}})
    elif method == "thread/start":
        threads += 1
        send({"id": msg["id"], "result": {"thread": {"id": "thread-%d" % threads}}})
    elif method == "turn/start":
        g = turn_start(p)
        send({"id": msg["id"], "result": next(g)})
        for _ in g:
            pass
    elif method == "turn/interrupt":
        send({"id": msg["id"], "result": {}})
        complete(p["threadId"], p["turnId"], status="interrupted")
    else:
        send({"id": msg["id"], "result": {}})
