#!/usr/bin/env python3
# gatebench — measure what an OpenAI-compatible LLM gateway costs per
# conversation, as llmsrv drives it.
#
# It replays a scripted agent conversation against /v1/chat/completions the
# way llmsrv's OpenAI backend sends one: the whole history every request, the
# Veltro system prompt, tool definitions, assistant tool_calls answered by
# role=tool results.  The tools are played here, deterministically: `read`
# returns a fixed pseudo-document per path, so two runs send the same bytes.
#
# Each request's latency and usage go to stdout as one JSON line; a summary
# goes to stderr at the end.  Usage is taken as the gateway gives it: an
# OpenAI usage object, with prompt_tokens_details.cached_tokens and the
# gates' own `gate` breakdown (cache reads and writes, API calls) when there.
#
#   gatebench.py -u http://127.0.0.1:11435/v1 -m haiku -t 4 -s 3 > run.jsonl
#
# -t turns, -s reads asked for in each turn (the model chooses how many
# requests that takes: in parallel, it is one).  -x sends `stream: true`.
# -k KEY sends prompt_cache_key=KEY (a session's key, as llmclient would).

import argparse
import hashlib
import json
import os
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

TOOLS = ["read", "list", "find", "grep", "write", "edit", "exec", "diff",
         "memory", "plan", "webfetch", "websearch", "task", "editor"]


def tooldoc(name):
    try:
        with open(os.path.join(ROOT, "lib/veltro/tools", name + ".txt")) as f:
            return f.read()
    except OSError:
        return ""


def tooldefs():
    """The shape agentlib's buildtooldefs gives, the descriptions the tools'
    own docs (whole: tools9p's schemas carry more than a summary)."""
    out = []
    for n in TOOLS:
        doc = tooldoc(n) or ("Run the %s tool." % n)
        if n == "read":
            params = {"type": "object", "properties": {
                "path": {"type": "string", "description": "File to read"}},
                "required": ["path"]}
        else:
            params = {"type": "object", "properties": {
                "args": {"type": "string",
                         "description": "Tool arguments as a single string"}},
                "required": ["args"]}
        out.append({"type": "function", "function": {
            "name": n, "description": doc[:4000], "parameters": params}})
    return out


def system_prompt():
    with open(os.path.join(ROOT, "lib/veltro/system.txt")) as f:
        return f.read()


WORDS = ("namespace mount bind export channel styx walk clunk qid fid "
         "server client kernel module limbo dis heap thread proc grant "
         "budget overlay promote audit signer factotum key cert").split()


def document(path, size=1800):
    """A deterministic pseudo-document for path."""
    h = hashlib.sha256(path.encode()).digest()
    seed = int.from_bytes(h[:8], "big")
    words = []
    n = 0
    while n < size:
        seed = (seed * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        w = WORDS[(seed >> 33) % len(WORDS)]
        words.append(w)
        n += len(w) + 1
    lines = [" ".join(words[i:i + 12]) for i in range(0, len(words), 12)]
    return "# %s\n%s\n" % (path, "\n".join(lines))


def run_tool(name, args):
    if name == "read":
        p = args.get("path") or args.get("args") or "?"
        return document(p.strip())
    return "Error: %s is not available in this benchmark" % name


def post(url, body, timeout):
    req = urllib.request.Request(
        url + "/chat/completions", data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        raw = r.read().decode()
    if body.get("stream"):
        return from_sse(raw)
    return json.loads(raw)


def from_sse(raw):
    """Fold an SSE response into a completion: content, tool_calls, usage."""
    content, calls, usage, finish = "", {}, None, None
    for line in raw.splitlines():
        if not line.startswith("data: ") or line == "data: [DONE]":
            continue
        ev = json.loads(line[6:])
        if "error" in ev:
            raise RuntimeError(json.dumps(ev["error"]))
        if ev.get("usage"):
            usage = ev["usage"]
        for ch in ev.get("choices") or []:
            d = ch.get("delta") or {}
            content += d.get("content") or ""
            for tc in d.get("tool_calls") or []:
                c = calls.setdefault(tc.get("index", 0), {
                    "id": "", "type": "function",
                    "function": {"name": "", "arguments": ""}})
                c["id"] = tc.get("id") or c["id"]
                f = tc.get("function") or {}
                c["function"]["name"] += f.get("name") or ""
                c["function"]["arguments"] += f.get("arguments") or ""
            finish = ch.get("finish_reason") or finish
    msg = {"role": "assistant", "content": content}
    if calls:
        msg["tool_calls"] = [calls[k] for k in sorted(calls)]
    return {"choices": [{"message": msg, "finish_reason": finish}],
            "usage": usage or {}}


def user_turn(t, steps):
    files = ", ".join("/n/notes/t%d-%d.txt" % (t, j) for j in range(steps))
    return ("Turn %d. Read these files with the read tool, one call per file: "
            "%s. Then give me one short line on each saying which word "
            "it uses most." % (t, files))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-u", "--url", default="http://127.0.0.1:11435/v1")
    ap.add_argument("-m", "--model", default="haiku")
    ap.add_argument("-t", "--turns", type=int, default=4)
    ap.add_argument("-s", "--steps", type=int, default=3)
    ap.add_argument("-x", "--stream", action="store_true")
    ap.add_argument("-k", "--cache-key", default="")
    ap.add_argument("--max-requests", type=int, default=80)
    ap.add_argument("--timeout", type=float, default=600)
    a = ap.parse_args()

    tools = tooldefs()
    messages = [{"role": "system", "content": system_prompt()}]
    tot = {"requests": 0, "seconds": 0.0, "prompt": 0, "cached": 0,
           "output": 0, "input": 0, "cache_read": 0, "cache_write": 0,
           "api_calls": 0}

    for t in range(a.turns):
        messages.append({"role": "user", "content": user_turn(t, a.steps)})
        step = 0
        while True:
            if tot["requests"] >= a.max_requests:
                sys.exit("gatebench: --max-requests reached")
            body = {"model": a.model, "messages": messages, "tools": tools,
                    "temperature": 0.7}
            if a.stream:
                body["stream"] = True
                body["stream_options"] = {"include_usage": True}
            if a.cache_key:
                body["prompt_cache_key"] = a.cache_key
            t0 = time.monotonic()
            resp = post(a.url, body, a.timeout)
            dt = time.monotonic() - t0
            ch = resp["choices"][0]
            msg = ch["message"]
            u = resp.get("usage") or {}
            g = u.get("gate") or {}
            calls = msg.get("tool_calls") or []
            rec = {"turn": t, "step": step, "seconds": round(dt, 3),
                   "kind": "tools" if calls else "final",
                   "ncalls": len(calls), "bytes_sent": len(json.dumps(body)),
                   "usage": u}
            print(json.dumps(rec), flush=True)
            tot["requests"] += 1
            tot["seconds"] += dt
            tot["prompt"] += int(u.get("prompt_tokens") or 0)
            tot["cached"] += int((u.get("prompt_tokens_details") or {}).get("cached_tokens") or 0)
            tot["output"] += int(u.get("completion_tokens") or 0)
            for k, gk in (("input", "input_tokens"),
                          ("cache_read", "cache_read_input_tokens"),
                          ("cache_write", "cache_creation_input_tokens"),
                          ("api_calls", "api_calls")):
                tot[k] += int(g.get(gk) or 0)
            am = {"role": "assistant", "content": msg.get("content") or ""}
            if calls:
                am["tool_calls"] = calls
            messages.append(am)
            if not calls:
                break
            for c in calls:
                f = c.get("function") or {}
                try:
                    args = json.loads(f.get("arguments") or "{}")
                except ValueError:
                    args = {}
                messages.append({"role": "tool", "tool_call_id": c.get("id", ""),
                                 "content": run_tool(f.get("name", ""), args)})
            step += 1

    tot["seconds"] = round(tot["seconds"], 2)
    print("gatebench: " + json.dumps(tot), file=sys.stderr)


if __name__ == "__main__":
    main()
