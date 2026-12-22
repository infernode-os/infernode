#!/usr/bin/env python3
# relay.py UPSTREAM PORT LOG — sits between llmsrv and a gateway: forwards /v1/* to UPSTREAM, logging each
# chat request's message count, its system prompt's hash and the usage the gate reported.
# With RELAY_WIRE=FILE each request's messages are kept there whole, with the time it was made.
import aiohttp, hashlib, json, os, sys, time
from aiohttp import web
UP, PORT, LOG = sys.argv[1], int(sys.argv[2]), sys.argv[3]
async def h(req):
    body = await req.read()
    t0 = time.time()
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=1800)) as s:
        async with s.request(req.method, UP + req.path, data=body,
                             headers={"Content-Type": "application/json"}) as r:
            resp = web.StreamResponse(status=r.status, headers={"Content-Type": r.headers.get("Content-Type", "application/json")})
            await resp.prepare(req)
            buf = b""
            async for chunk in r.content.iter_any():
                buf += chunk
                await resp.write(chunk)
            await resp.write_eof()
    if req.path.endswith("/chat/completions"):
        rb = json.loads(body)
        usage = None; finish = None; content = ""
        text = buf.decode("utf-8", "replace")
        for part in ([text] if not text.startswith(("data:", ":")) else
                     [l[5:].strip() for l in text.splitlines() if l.startswith("data:")]):
            try:
                o = json.loads(part)
            except Exception:
                continue
            usage = o.get("usage") or usage
            for c in o.get("choices") or []:
                finish = c.get("finish_reason") or finish
                d = c.get("message") or c.get("delta") or {}
                content += d.get("content") or ""
        msgs = rb.get("messages", [])
        sysp = msgs[0].get("content") if msgs and msgs[0].get("role") == "system" else None
        syshash = hashlib.sha256(json.dumps(sysp).encode()).hexdigest()[:16] if sysp is not None else None
        with open(LOG, "a") as f:
            f.write(json.dumps({"at": round(t0, 2), "t": round(time.time() - t0, 2), "nmsg": len(rb.get("messages", [])),
                "roles": "".join(m["role"][0] for m in rb.get("messages", [])),
                "effort": rb.get("reasoning_effort"), "stream": rb.get("stream"),
                "ntools": len(rb.get("tools") or []), "finish": finish,
                "usage": usage, "sys": syshash, "content": content[:200]}) + "\n")
        if os.environ.get("RELAY_WIRE"):
            with open(os.environ["RELAY_WIRE"], "a") as f:
                f.write(json.dumps({"at": round(t0, 2), "end": round(time.time(), 2), "messages": msgs, "content": content}) + "\n")
    return resp
app = web.Application(client_max_size=1 << 26)
app.router.add_route("*", "/{tail:.*}", h)
web.run_app(app, host="127.0.0.1", port=PORT, print=None, handler_cancellation=True)
