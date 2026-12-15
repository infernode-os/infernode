#!/usr/bin/env python3
# relay.py UPSTREAM PORT LOG - between llmsrv and a gate: forwards
# /v1/* to UPSTREAM and logs each chat request as a JSON line with the
# wall-clock start and end, the gate's usage, the finish reason and the
# names of the tools the model called (the grind's model-time account;
# tools/gate-bench/relay.py logs durations only).
import json
import sys
import time

import aiohttp
from aiohttp import web

UP, PORT, LOG = sys.argv[1], int(sys.argv[2]), sys.argv[3]


async def h(req):
    body = await req.read()
    t0 = time.time()
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=1800)) as s:
        async with s.request(req.method, UP + req.path, data=body if body else None,
                             headers={"Content-Type": "application/json"}) as r:
            resp = web.StreamResponse(status=r.status, headers={"Content-Type": r.headers.get("Content-Type", "application/json")})
            await resp.prepare(req)
            buf = b""
            async for chunk in r.content.iter_any():
                buf += chunk
                await resp.write(chunk)
            await resp.write_eof()
    t1 = time.time()
    if req.path.endswith("/chat/completions"):
        rb = json.loads(body)
        usage = finish = None
        tools = []
        text = buf.decode("utf-8", "replace")
        parts = [text] if not text.lstrip().startswith(("data:", ":")) else \
            [l[5:].strip() for l in text.splitlines() if l.startswith("data:")]
        for part in parts:
            try:
                o = json.loads(part)
            except Exception:
                continue
            usage = o.get("usage") or usage
            for c in o.get("choices") or []:
                finish = c.get("finish_reason") or finish
                d = c.get("message") or c.get("delta") or {}
                for tc in d.get("tool_calls") or []:
                    fn = tc.get("function") or {}
                    tools.append((fn.get("name"), (fn.get("arguments") or "")[:300]))
        with open(LOG, "a") as f:
            f.write(json.dumps({"t0": t0, "t1": t1, "status": r.status, "nmsg": len(rb.get("messages", [])),
                                "model": rb.get("model"), "finish": finish, "usage": usage, "tools": tools}) + "\n")
    return resp


app = web.Application(client_max_size=256 * 1024 * 1024)
app.router.add_route("*", "/{tail:.*}", h)
web.run_app(app, host="127.0.0.1", port=PORT, print=None)
