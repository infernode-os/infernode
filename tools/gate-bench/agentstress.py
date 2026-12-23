#!/usr/bin/env python3
"""Where agents talking to agents breaks (tools/gate-bench/CAMPAIGN.md, T8):
each experiment turns one thing up until something gives, with a model
that answers at once and does exactly as it is told, so that what gives
is InferNode's and not a model's.  No login, nothing billed.

    agentstress.py [-o OUTDIR] EXPERIMENT [key=value ...]

Machines are emulators with roots of their own (dis and lib shared, tmp,
usr and mnt not), a signer and certificates made for the run; one lends
the other the agent it serves, over an authenticated mount encrypted
with AES-256-GCM (plain=1: neither), through a tap that records what
crosses and can delay, cut, stall or corrupt it.

Each experiment prints a line per step and what broke; OUTDIR keeps the
machines' output."""

import collections
import json
import os
import random
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
EMU = os.environ.get("EMU") or os.path.join(ROOT, "emu/Linux/o.emu")
T0 = time.time()


def say(*a):
    print("%7.1f" % (time.time() - T0), *a, flush=True)


# ------------------------------------------------------------ the model

FRAME = "written to your input by another agent"


def text(m):
    c = m.get("content")
    if isinstance(c, list):
        c = "\n".join(p.get("text", "") for p in c if isinstance(p, dict))
    return c or ""


class Turn:
    """One request, as a policy sees it: the last message with an order in
    it (a line "@name args"), and the model's steps and their results since."""

    def __init__(self, body):
        self.model = body.get("model", "")
        self.ms = [m for m in body["messages"] if m["role"] != "system"]
        self.order, self.args, self.step, self.results, self.agent = None, "", 0, [], False
        self.whole = ""
        for m in self.ms:
            if m["role"] == "user":
                t = text(m)
                f = re.search(r"^@(\w+) ?([^\n]*)", t, re.M)
                if f and not t.startswith("[harness note]"):
                    self.order, self.args, self.step, self.results = f.group(1), f.group(2), 0, []
                    self.whole = t[f.start():]
                    self.agent = FRAME in t
            elif m["role"] == "assistant":
                self.step += 1
            elif m["role"] == "tool":
                self.results.append(text(m))


def call(name, args):
    return ("call", name, args)


class Model:
    """policies: order (or "*", any) -> fn(turn) -> text, call or list of calls."""

    def __init__(self, policies):
        self.policies, self.log, self.lock = policies, collections.deque(maxlen=200000), threading.Lock()
        self.n, self.bytes, self.seq = 0, 0, 0
        self.delay = 0
        me = self

        class H(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def out(self, b, ctype="application/json", code=200):
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                try:
                    self.wfile.write(b)
                except OSError:		# a cancelled request's
                    self.close_connection = True

            def do_GET(self):
                if self.path.endswith("/models"):
                    return self.out(b'{"data":[{"id":"stress","max_model_len":100000000}]}')
                self.out(b"", code=404)

            def do_POST(self):
                n = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(n) or b"{}"
                if not self.path.endswith("/chat/completions"):
                    return self.out(b"", code=404)
                self.out(*me.answer(json.loads(raw), len(raw)))

            def log_message(self, *a):
                pass

        ThreadingHTTPServer.request_queue_size = 256
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.srv.daemon_threads = True
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def answer(self, body, n):
        t = Turn(body)
        with self.lock:
            self.n += 1
            self.bytes += n
            self.seq += 1
            seq = self.seq
        try:
            f = self.policies.get(t.order) or self.policies.get("*")
            r = f(t) if f else "no order"
        except Exception as e:
            r = "policy failed: %r" % e
            say("POLICY", t.order, repr(e))
        self.log.append((time.time() - T0, t.model, t.order, t.args[:80], t.step, n))
        if self.delay:
            time.sleep(self.delay)
        calls = [] if isinstance(r, str) else ([r] if isinstance(r, tuple) else r)
        tc = [{"index": i, "id": "c%d_%d" % (seq, i), "type": "function",
               "function": {"name": c[1], "arguments": json.dumps(c[2])}} for i, c in enumerate(calls)]
        d = {"role": "assistant", "content": r if isinstance(r, str) else None}
        if tc:
            d["tool_calls"] = tc
        fin = "tool_calls" if tc else "stop"
        us = {"prompt_tokens": n // 4, "completion_tokens": 5, "total_tokens": n // 4 + 5}
        if body.get("stream"):
            ev = [{"choices": [{"index": 0, "delta": d, "finish_reason": None}]},
                  {"choices": [{"index": 0, "delta": {}, "finish_reason": fin}], "usage": us}]
            return ("".join("data: " + json.dumps(e) + "\n\n" for e in ev) + "data: [DONE]\n\n").encode(), "text/event-stream"
        return (json.dumps({"choices": [{"index": 0, "message": d, "finish_reason": fin}], "usage": us}).encode(),)


def agent(cmd, args=""):
    return call("agent", {"command": cmd, "args": args})


# ------------------------------------------------------------ the wire

class Tap:
    """A TCP relay to a port, which can be made a bad link."""

    def __init__(self, target):
        self.target, self.delay, self.stalled = target, 0.0, False
        self.flip = self.rst = False
        self.kept, self.up, self.down, self.conns, self.nconn = [], 0, 0, [], 0
        self.keepmax = 8 << 20
        self.s = socket.socket()
        self.s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.s.bind(("127.0.0.1", 0))
        self.s.listen(64)
        self.port = self.s.getsockname()[1]
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            c, _ = self.s.accept()
            try:
                t = socket.create_connection(("127.0.0.1", self.target))
            except OSError:
                c.close()
                continue
            for s in (c, t):
                s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self.nconn += 1
            self.conns.append((c, t))
            threading.Thread(target=self.pump, args=(c, t, 0), daemon=True).start()
            threading.Thread(target=self.pump, args=(t, c, 1), daemon=True).start()

    def pump(self, a, b, way):
        try:
            while True:
                d = a.recv(65536)
                if not d:
                    break
                if way:
                    self.down += len(d)
                else:
                    self.up += len(d)
                if self.keepmax > 0:
                    self.kept.append(d)
                    self.keepmax -= len(d)
                if self.delay:
                    time.sleep(self.delay)
                while self.stalled:
                    time.sleep(0.05)
                if self.flip and len(d) > 8:
                    self.flip = False
                    d = bytearray(d)
                    d[len(d) // 2] ^= 1
                    d = bytes(d)
                b.sendall(d)
        except OSError:
            pass
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def cut(self):
        for c, t in self.conns:
            for s in (c, t):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
        self.conns = []

    def carried(self):
        return b"".join(self.kept)


# ------------------------------------------------------------ the machines

def freeport():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Rig:
    def __init__(self, policies, out):
        self.model = Model(policies)
        self.out = out
        self.work = tempfile.mkdtemp(prefix="agentstress.")
        self.machines = []
        self.keys = None

    def mkkeys(self):
        d = os.path.join(self.work, "keys")
        os.makedirs(d)
        m = Machine(self, "keygen")
        os.symlink(d, m.root + "/usr/keys")
        m.start("user=`{cat /dev/user}\nauth/createsignerkey -f /usr/keys/signer stress-signer\n"
                "auth/mkauthinfo -k 'key=/usr/keys/signer' $user /usr/keys/k\necho KE^YS\n")	# (the console echoes what is typed)
        m.wait("KEYS", 120)
        m.kill()
        if not os.path.exists(d + "/k"):
            raise SystemExit("no keys: " + m.log())
        self.keys = d

    def close(self):
        for m in self.machines:
            m.kill()
        if self.out:
            os.makedirs(self.out, exist_ok=True)
            for m in self.machines:
                if not os.path.exists(m.logf):
                    continue
                shutil.copy(m.logf, os.path.join(self.out, m.name + ".log"))
                for f in os.listdir(m.root + "/usr/s"):
                    if f.endswith(".err"):
                        shutil.copy(m.root + "/usr/s/" + f, os.path.join(self.out, m.name + "." + f))
        shutil.rmtree(self.work, ignore_errors=True)


class Machine:
    """An emulator with a root of its own, driven at its shell."""

    def __init__(self, rig, name, heap="512m"):
        self.rig, self.name, self.heap = rig, name, heap
        self.root = os.path.join(rig.work, name)
        os.makedirs(self.root + "/usr/s")
        for d in ("dis", "lib", "locale", "module"):
            # links, not symbolic ones: a confined name space takes no /dis
            # that is a symbolic link
            subprocess.run(["cp", "-al" if self.rig.work.startswith(ROOT) else "-a", os.path.join(ROOT, d), self.root], check=True)
        for d in ("mnt", "n"):
            subprocess.run(["cp", "-a", os.path.join(ROOT, d), self.root], check=True)
        os.makedirs(self.root + "/tmp")
        subprocess.run(["cp", "-a", os.path.join(ROOT, "usr/inferno"), self.root + "/usr/inferno"], check=True)
        self.logf = self.root + "/log"
        self.p, self.n = None, 0
        rig.machines.append(self)

    def start(self, first=""):
        env = dict(os.environ, OPENAI_API_KEY="none", SDL_VIDEODRIVER="dummy")
        for k in list(env):
            if k.upper().endswith("_PROXY"):
                del env[k]
        self.p = subprocess.Popen([EMU] + os.environ.get("EMUFLAGS", "-c1").split() + ["-pheap=" + self.heap, "-pmain=" + self.heap, "-r" + self.root, "/dis/sh.dis"],
                                  stdin=subprocess.PIPE, stdout=open(self.logf, "ab"),
                                  stderr=subprocess.STDOUT, env=env)
        self.type("load std\nbind -a '#I' /net\nndb/cs\n" + first)

    def type(self, s):
        try:
            self.p.stdin.write(s.encode())
            self.p.stdin.flush()
        except OSError:
            pass

    def log(self):
        with open(self.logf, "rb") as f:
            # the shell's prompts, which come before what it prints
            return re.sub(r"^(; )+", "", f.read().decode("utf-8", "replace"), flags=re.M)

    def wait(self, what, secs):
        t = time.time()
        while time.time() - t < secs:
            if what in self.log():
                return True
            if self.p.poll() is not None:
                return False
            time.sleep(0.05)
        return False

    def cmd(self, s, secs=60):
        """What s printed; None if the shell did not come back in time."""
        self.n += 1
        a, b = "<<%d" % self.n, ">>%d" % self.n
        self.type("echo '%s'\n%s\necho '%s'\n" % (a, s, b))
        if not self.wait("\n" + b + "\n", secs):
            return None
        t = self.log()
        return t[t.rindex(a + "\n") + len(a) + 1:t.rindex("\n" + b + "\n") + 1]

    def put(self, name, data):
        with open(self.root + "/usr/s/" + name, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
        return "/usr/s/" + name

    def get(self, name):
        try:
            with open(self.root + "/usr/s/" + name, "rb") as f:
                return f.read().decode("utf-8", "replace")
        except OSError:
            return ""

    def stack(self, tools="-b read,list,write,agent read list write agent", limits=None, llmargs="", port=None, model=None, paths="-p /usr/s:ro"):
        """The agent stack: a model service, a tool server and a harness."""
        self.type("llmsrv " + llmargs + " -b openai -u http://127.0.0.1:%d/v1 -M %s >[2] /usr/s/llmsrv.err &\nsleep 1\n"
                  "/dis/veltro/tools9p.dis %s >[2] /usr/s/tools9p.err\n"
                  "mkdir -p /n/client /n/peer\n"
                  "/dis/veltro/veltrosrv.dis %s -c /n/client >[2] /usr/s/veltrosrv.err\n"
                  % (port or self.rig.model.port, model or self.name, tools, paths))
        for k, v in (limits or {}).items():
            self.type("echo limit %s %d > /mnt/toolctl/ctl\n" % (k, v))
        self.type("echo STACK_UP\n")
        if not self.wait("\nSTACK_UP", 60) and not self.log().startswith("STACK_UP"):
            raise SystemExit(self.name + ": the stack did not come up\n" + self.log()[-800:])

    def serve(self, plain=False):
        """The client view of its harness on a port; a tap in front."""
        port = freeport()
        k = "-A"
        if not plain:
            shutil.copy(self.rig.keys + "/k", self.root + "/usr/s/key")
            k = "-L 64 -R 64 -P 64 -k /usr/s/key"
        self.type("listen %s 'tcp!127.0.0.1!%d' {export /n/client} &\nsleep 1\n" % (k, port))
        self.cmd("", 20)
        return Tap(port)

    def mount(self, tap, at="/n/peer", plain=False, lend=True, secs=60, create=False):
        k = "-A"
        if not plain:
            shutil.copy(self.rig.keys + "/k", self.root + "/usr/s/key")
            k = "-k /usr/s/key"
        if create:
            k = "-c " + k
        s = "mkdir -p %s; mount %s 'tcp!127.0.0.1!%d' %s" % (at, k, tap.port, at)
        if lend:
            s += "; echo lend %s > /mnt/toolctl/ctl" % at
        return self.cmd(s, secs)

    def session(self):
        self.n += 1
        v = "sid"
        r = self.cmd("%s=`{cat /mnt/veltro/new}; echo gate off > /mnt/veltro/$%s/ctl; echo maxsteps 500 > /mnt/veltro/$%s/ctl; echo id $%s" % (v, v, v, v))
        m = re.search(r"id (\d+)", r or "")
        if not m:
            raise RuntimeError("%s: no session: %r" % (self.name, r))
        return m.group(1)

    def ask(self, sid, order, secs=120):
        """An order given a session as the user, and its turn waited for."""
        f = self.put("in.%s" % sid, order)
        t = time.time()
        r = self.cmd("cat %s > /mnt/veltro/%s/input; cat /mnt/veltro/%s/text > /usr/s/out.%s" % (f, sid, sid, sid), secs)
        return r is not None, time.time() - t

    def answer(self, sid):
        t = self.get("out." + sid)
        return t[t.rfind("== veltro"):]

    def rss(self):
        try:
            with open("/proc/%d/status" % self.p.pid) as f:
                return int(re.search(r"VmRSS:\s+(\d+)", f.read()).group(1)) // 1024
        except (OSError, AttributeError):
            return -1

    def alive(self):
        return self.p.poll() is None

    def counts(self):
        r = self.cmd("ls /prog | wc -l; cat /dev/memory", 60)
        if r is None:
            return "shell gone"
        l = [x.split() for x in r.splitlines() if x.strip()]
        # (another of the machine's programs may print among them)
        d = {"progs": next((int(x[0]) for x in l if len(x) == 1 and x[0].isdigit()), -1)}
        for x in l:
            if x[-1] in ("main", "heap") and x[0].isdigit():
                d[x[-1] + "K"] = int(x[0]) // 1024
        d["rssM"] = self.rss()
        return d

    def faults(self):
        bad = []
        for f in ["log"] + ["usr/s/" + x for x in os.listdir(self.root + "/usr/s") if x.endswith(".err")]:
            with open(os.path.join(self.root, f), "rb") as h:
                for l in h.read().decode("utf-8", "replace").splitlines():
                    if re.search(r"panic|Broken|dereference of nil|array bounds|out of memory|pool .*full|allocation|too many", l, re.I):
                        bad.append(f + ": " + l[:200])
        return bad[:8]

    def kill(self):
        if self.p and self.p.poll() is None:
            self.p.kill()
            self.p.wait()


def pair(rig, plain=False, both=False, **kw):
    """Machine a, lent the agent machine b serves (both: and b, a's)."""
    if not plain:
        rig.mkkeys()
    a, b = Machine(rig, "a"), Machine(rig, "b")
    for m in (a, b):
        m.start()
        m.stack(**kw)
    tap = b.serve(plain)
    r = a.mount(tap, plain=plain)
    l = a.cmd("cat /mnt/toolctl/agents/ctl")
    if "/n/peer" not in (l or ""):
        raise SystemExit("not lent: %r %r\n%s\n%s" % (r, l, a.log()[-600:], b.log()[-600:]))
    tap2 = None
    if both:
        tap2 = a.serve(plain)
        b.mount(tap2, plain=plain)
        l = b.cmd("cat /mnt/toolctl/agents/ctl")
        if "/n/peer" not in (l or ""):
            raise SystemExit("not lent back: %r" % l)
    return a, b, tap, tap2


# ------------------------------------------------------------ experiments

EXP = {}


def experiment(f):
    EXP[f.__name__] = f
    return f


def payload(kind, n):
    rnd = random.Random(n)
    if kind == "ascii":
        w = lambda: "".join(rnd.choice("abcdefghijklmnop") for _ in range(rnd.randint(1, 11)))
    elif kind == "utf8":
        w = lambda: "".join(rnd.choice("aé漢字🚀жΩ") for _ in range(rnd.randint(1, 7)))
    out, size, i = [], 0, 0
    while size < n:
        i += 1
        # blank lines, indents and the harness's own headings among them
        l = {5: "", 9: "\tindented " + w(), 13: "== note", 17: "== user"}.get(i % 23) if kind == "ascii" and n > 200 else None
        if l is None:
            l = " ".join(w() for _ in range(8))
        out.append(l)
        size += len((l + "\n").encode())
    return "\n".join(out) + "\nEND"


def kind_first(P):
    return next(k for k in P if k.startswith("ascii-"))


def spilled(m, path):
    """A path of an agent's workspace, on the host."""
    for base, _, fs in os.walk(m.root + "/tmp"):
        if os.path.basename(path) in fs:
            return os.path.join(base, os.path.basename(path))
    return m.root + path


@experiment
def fidelity(o, out):
    """What one agent says is what the other is given, both ways, by size."""
    P = {}

    def relay(t):
        k = t.args
        if o.get("local"):
            if t.step == 0:
                return agent("new", "tools=read")
            if t.step == 1:
                P["id"] = re.search(r"agent (\d+) made", t.results[-1]).group(1)
                return agent("ask", "%s @echo %s\n%s" % (P["id"], k, P[k]))
            if t.step == 2:
                P["got " + k] = t.results[-1]
                return agent("close", P["id"])
            return "relayed"
        if t.step == 0:
            return agent("ask", "1 @echo %s\n%s" % (k, P[k]))
        P["got " + k] = t.results[-1]
        return "relayed"

    def echo(t):
        P["heard " + t.args] = t.whole.split("\n", 1)[1] if "\n" in t.whole else ""
        return P[t.args]

    rig = Rig({"relay": relay, "echo": echo}, out)
    bad = 0
    try:
        if o.get("local"):
            # an agent of its own, on the same machine, in place of a lent one
            a = b = Machine(rig, "a")
            a.start()
            a.stack()
            tap = Tap(1)
        else:
            a, b, tap, _ = pair(rig, plain=bool(o.get("plain")))
        for kind in ("ascii", "utf8"):
            for n in [int(x) for x in o.get("sizes", "100,4000,8000,12000,30000,60000,130000,250000,500000,900000").split(",")]:
                k = "%s-%d" % (kind, n)
                P[k] = payload(kind, n)
                s = a.session()
                ok, dt = a.ask(s, "@relay " + k, 90)
                heard, got = P.get("heard " + k), P.get("got " + k, "")
                said = got.split("answered:\n", 1)[-1]
                # a result too long for the model is kept in the workspace
                sp = re.search(r"whole output is at (\S+?):", got)
                if sp:
                    try:
                        with open(spilled(a, sp.group(1)), "rb") as f:
                            said = f.read().decode("utf-8", "replace").split("answered:\n", 1)[-1]
                    except OSError as e:
                        said = "spill not found: %s" % e
                # a line that reads as the harness's own heading is indented
                want = re.sub(r"^== ", " == ", P[k], flags=re.M)
                heard, said = [x and re.sub(r"^== ", " == ", x, flags=re.M) for x in (heard, said)]
                h = "whole" if heard is not None and heard.strip() == want.strip() else "DIFFERS" if heard is not None else "NEVER HEARD"
                g = "whole" if said.strip() == want.strip() else "DIFFERS"
                cutat = said.find("\n(cut here: ")
                if h != "whole" or g != "whole" and not (cutat > 200000 and want.startswith(said[:cutat].lstrip())):
                    bad += 1
                d = ""
                for name, x in (("heard", heard or ""), ("answer", said)):
                    y = want.strip()
                    x = x.strip()
                    if x != y:
                        i = next((i for i, (p, q) in enumerate(zip(x, y)) if p != q), min(len(x), len(y)))
                        d += " %s: %d chars for %d, first differs at char %d (byte %d): %r for %r;" % (
                            name, len(x), len(y), i, len(y[:i].encode()), x[i:i + 60], y[i:i + 30])
                say("%-14s heard %s, answer %s, %.1fs%s" % (k, h, g, dt, d + ("" if ok else " TURN NOT DONE")))
        wire = tap.carried()
        if not o.get("plain") and not o.get("local"):
            bad += P[kind_first(P)][:30].encode() in wire
            say("the peer's words cross in clear:", P[kind_first(P)][:30].encode() in wire, "bytes seen", len(wire))
        say("faults", a.faults(), b.faults(), a.counts(), b.counts())
    finally:
        rig.close()
    return bad


@experiment
def pingpong(o, out):
    """Two agents on two machines, each lent the other's, that answer a
    message with a message: does anything end it?"""
    secs = int(o.get("secs", 60))
    N = [0]

    def ping(t):
        n = int(t.args.split()[0])
        if t.step == 0:
            N[0] = max(N[0], n)
            return agent(o.get("how", "send"), "1 @ping %d" % (n + 1))
        if "error" in t.results[-1]:
            N.append((n, t.model, t.results[-1][:120]))
        return "ok"

    rig = Rig({"ping": ping}, out)
    bad = 1
    try:
        a, b, tap, tap2 = pair(rig, both=True)
        s = a.session()
        f = a.put("p", "@ping 1")
        a.cmd("cat %s > /mnt/veltro/%s/input" % (f, s))
        last = 0
        for i in range(max(1, secs // 10)):
            time.sleep(10)
            say("messages %d (+%d), requests %d, %dK sent to the model; a %s b %s" % (
                N[0], N[0] - last, rig.model.n, rig.model.bytes // 1024, a.counts(), b.counts()))
            if N[0] == last:
                say("it has stopped")
                bad = int(last > 40 or last < 10)
                break
            last = N[0]
        say("refused or failed:", N[1:][:5], len(N) - 1)
        t = time.time()
        a.cmd("echo cancel > /mnt/veltro/%s/ctl" % s, 60)
        n1 = N[0]
        time.sleep(3)
        say("cancelled at a's user session in %.1fs; messages in the 3s after: %d" % (time.time() - t - 3, N[0] - n1))
        for m in (a, b):
            say(m.name, "sessions", (m.cmd("for i in /mnt/veltro/[0-9]* {echo $i `{cat $i/status}}") or "").split("\n"))
        a.cmd("echo unlend /n/peer > /mnt/toolctl/ctl", 60)
        n1 = N[0]
        time.sleep(3)
        say("unlent at a: messages in the 3s after:", N[0] - n1)
        say("faults", a.faults(), b.faults())
    finally:
        rig.close()
    return bad


@experiment
def mesh(o, out):
    """N machines, each lent every other's agent (ring: the next one's),
    whose agents answer a message with one to each they are lent.  A count
    of hops bounds how long a chain is and not how wide it grows (2^32,
    for three at a limit of 32): does it end?  hops=N sets the limit."""
    n, secs, ring = int(o.get("n", 3)), int(o.get("secs", 60)), "ring" in o
    how = o.get("how", "send")
    limits = {"hops": int(o["hops"])} if "hops" in o else None
    turns, deepest, refused = [0], [0], {}

    def ping(t):
        k = int(t.args.split()[0])
        if t.step == 0:
            turns[0] += 1
            deepest[0] = max(deepest[0], k)
            return [agent(how, "%d @ping %d" % (i + 1, k + 1)) for i in range(1 if ring else n - 1)]
        for r in t.results:
            if "error" in r:
                refused[r[:90]] = refused.get(r[:90], 0) + 1
        return "ok"
    rig = Rig({"ping": ping}, out)
    bad = 1
    try:
        rig.mkkeys()
        ms = [Machine(rig, "m%d" % i, heap="256m") for i in range(n)]
        for m in ms:
            m.start()
            m.stack(limits=limits)
        taps = [m.serve() for m in ms]
        for i, m in enumerate(ms):
            for j in range(1, 2 if ring else n):
                m.mount(taps[(i + j) % n], at="/n/p%d" % j)
        s = ms[0].session()
        ms[0].cmd("cat %s > /mnt/veltro/%s/input" % (ms[0].put("p", "@ping 1"), s))
        last = -1
        for i in range(max(1, secs // 5)):
            time.sleep(5)
            say("turns %d (+%d), deepest %d, %dK sent to the model, rss %s" % (
                turns[0], turns[0] - max(last, 0), deepest[0], rig.model.bytes // 1024, [m.counts() for m in ms[:2]]))
            if turns[0] == last:
                say("it has stopped")
                bad = 0
                break
            last = turns[0]
        say("refused:", refused)
        # The user's turn sends n - 1 messages, and for each a machine has
        # so many turns that may send: twice that is more than it can take.
        if limits and turns[0] > 2 * (n - 1) * n * limits["hops"]:
            say("%d turns: the messages spread" % turns[0])
            bad = 1
        if bad:
            t = time.time()
            ms[0].cmd("echo cancel > /mnt/veltro/%s/ctl" % s, 60)
            k = turns[0]
            time.sleep(5)
            say("cancelled at the user's session in %.1fs; turns in the 5s after: %d" % (time.time() - t - 5, turns[0] - k))
        say("faults", [m.faults() for m in ms])
    finally:
        rig.close()
    return bad


@experiment
def tree(o, out):
    """An agent that makes FAN agents, each of which makes FAN, DEPTH deep,
    all alive at once; each answers with how many there are below it."""
    def grow(t):
        d, fan = [int(x) for x in t.args.split()[:2]]
        if d == 0:
            return "COUNT 1"
        # by what it was told, not by steps: a note that one has answered
        # may come between
        made = [m for r in t.results for m in re.findall(r"^agent (\d+) made", r)]
        bad = [r for r in t.results if re.match(r"error", r)]
        if bad:
            fails.append((d, bad[0][:160], len(bad)))
        if not t.results:
            return [agent("new", "tools=agent") for _ in range(fan)]
        if not made:
            return "COUNT 1"
        if not any(r.startswith("sent to") for r in t.results):
            return [agent("send", "%s @grow %d %d" % (i, d - 1, fan)) for i in made]
        said = [r for r in t.results if "answered:" in r]
        if len(said) < len(made) and len(t.results) < 4 * fan:
            return [agent("wait", i) for i in made]
        return "COUNT %d" % (1 + sum(int(x) for r in said for x in re.findall(r"COUNT (\d+)", r)))
    fails, bad_ = [], 0
    rig = Rig({"grow": grow}, out)
    try:
        for spec in o.get("shapes", "1x4,2x4,1x16,3x4,2x10").split(","):
            d, fan = [int(x) for x in spec.split("x")]
            want = sum(fan ** i for i in range(d + 1))
            fails.clear()
            m = Machine(rig, "t" + spec, heap=o.get("heap", "1024m"))
            m.start()
            m.stack(limits={"agents": 100000, "children": 100000})
            base = m.counts()
            s = m.session()
            ok, dt = m.ask(s, "@grow %d %d" % (d, fan), int(o.get("secs", 180)))
            got = re.search(r"COUNT (\d+)", m.answer(s))
            got = int(got.group(1)) if got else None
            c = m.counts()
            say("%-6s %4d agents: counted %s %s in %.0fs; before %s with them %s" % (
                spec, want - 1, got, "RIGHT" if got == want else "WRONG", dt, base, c))
            t = time.time()
            m.cmd("echo close > /mnt/veltro/%s/ctl" % s, 120)
            shut = time.time() - t
            left = m.cmd("sleep 2; cat /mnt/toolctl/agents/ctl", 60)
            # the write, which every other session's requests wait behind
            say("       close answered in %.1fs, after %s; left %r; failed: %s; faults: %s" % (
                shut, m.counts(), (left or "").split("\n")[0], fails[:3], m.faults()))
            m.kill()
            if got != want or fails or shut > 3:
                bad_ = 1
                break
    finally:
        rig.close()
    return bad_


@experiment
def churn(o, out):
    """One session that makes an agent, asks it and closes it, over and
    over: what is left behind?  llm=N: a model service of N sessions."""
    def churn(t):
        k = t.step % 3
        if t.step >= 3 * per:
            return "done"
        if k == 0:
            return agent("new", "tools=read")
        i = re.findall(r"agent (\d+) made", "\n".join(t.results[-2:]))
        if not i:
            fails.append(t.results[-1][:200])
            return "failed"
        return agent("ask", i[-1] + " @hello") if k == 1 else agent("close", i[-1])
    fails = []
    per = int(o.get("per", 50))
    bad = 0
    rig = Rig({"churn": churn, "hello": lambda t: "hello"}, out)
    try:
        m = Machine(rig, "churn")
        m.start()
        m.stack(llmargs="-n %d" % int(o.get("llm", 128)))
        for r in range(int(o.get("rounds", 10))):
            s = m.session()
            ok, dt = m.ask(s, "@churn", 300)
            m.cmd("echo close > /mnt/veltro/%s/ctl; sleep 1" % s)
            tmp = sum(len(f) for _, _, f in os.walk(m.root + "/tmp")), sum(len(d) for _, d, _ in os.walk(m.root + "/tmp"))
            say("%d made and closed, %.0f ms each, %s, tmp files %d dirs %d, failed %s%s" % (
                (r + 1) * per, dt * 1000 / per, m.counts(), tmp[0], tmp[1], fails[:2], "" if ok else " NOT DONE"))
            if r == 0:
                first = tmp[1]
            elif tmp[1] - first > per // 2:
                bad = 1		# directories left behind
            if not ok or not m.alive() or fails:
                bad = 1
                break
        say("faults", m.faults())
        bad = bad or bool(m.faults())
    finally:
        rig.close()
    return bad


@experiment
def sessions(o, out):
    """N sessions of one harness at once, each making STEPS tool calls
    whose results are its own.  llm=N: a model service of N sessions."""
    steps = int(o.get("steps", 20))
    wrong = []
    bad = 0

    def work(t):
        n = t.args.strip()
        if t.results and ("file of %s." % n) not in t.results[-1]:
            wrong.append((n, t.results[-1][:120]))
        if t.step < steps:
            return call("read", {"path": "/usr/s/f%s" % n})
        return "FINISHED %s" % n
    rig = Rig({"work": work}, out)
    try:
        m = Machine(rig, "many", heap="1024m")
        m.start()
        m.stack(llmargs="-n %d" % int(o.get("llm", 128)))
        for n in [int(x) for x in o.get("n", "1,4,16,64,128,256").split(",")]:
            ids = []
            for i in range(n):
                ids.append(m.session())
            for i in ids:
                m.put("f" + i, "the file of %s.\n" % i)
                m.put("w" + i, "@work %s" % i)
            # from a file: a line typed at the console holds a kilobyte
            m.put("ids", " ".join(ids))
            t = time.time()
            q = rig.model.n
            m.cmd("for i in %s {cat /usr/s/w$i > /mnt/veltro/$i/input}" % "`{cat /usr/s/ids}", 120)
            r = m.cmd("for i in %s {cat /mnt/veltro/$i/text > /usr/s/out.$i}" % "`{cat /usr/s/ids}", int(o.get("secs", 300)))
            dt = time.time() - t
            done = sum("FINISHED %s" % i in m.answer(i) for i in ids)
            say("%3d sessions: %d finished in %.1fs, %.0f calls/s, wrong results %d %s, %s, faults %s" % (
                n, done, dt, (rig.model.n - q) / dt, len(wrong), wrong[:2], m.counts(), m.faults()))
            m.cmd("for i in %s {echo close > /mnt/veltro/$i/ctl}" % "`{cat /usr/s/ids}", 120)
            if done < n or wrong:
                bad = 1
                break
    finally:
        rig.close()
    return bad


@experiment
def longtalk(o, out):
    """One conversation with a lent agent, message after message: what
    does the n-th cost?"""
    total, size = int(o.get("n", 1000)), int(o.get("size", 1000))
    pad = ("word " * (size // 5 + 1))[:size]

    def talk(t):
        a, k = [int(x) for x in t.args.split()]
        if t.results and "ACK %d " % (a + t.step - 1) not in t.results[-1]:
            wrong.append((a + t.step - 1, t.results[-1][:160]))
        if t.step < k:
            return agent("ask", "1 @ack %d" % (a + t.step))
        return "done"
    wrong = []
    rig = Rig({"talk": talk, "ack": lambda t: "ACK %s %s" % (t.args.strip(), pad)}, out)
    try:
        a, b, tap, _ = pair(rig)
        per = 50
        for i in range(0, total, per):
            s = a.session()
            d0 = tap.down
            ok, dt = a.ask(s, "@talk %d %d" % (i, per), 600)
            say("messages %d-%d: %.0f ms each, %dK each over the link, wrong %d %s; a %s b %s%s" % (
                i, i + per, dt * 1000 / per, (tap.down - d0) // 1024 // per, len(wrong), wrong[:1], a.counts(), b.counts(), "" if ok else " NOT DONE"))
            a.cmd("echo close > /mnt/veltro/%s/ctl" % s)
            if not ok or wrong:
                break
        say("faults", a.faults(), b.faults())
    finally:
        rig.close()


@experiment
def badlink(o, out):
    """The link between two machines goes wrong while an agent waits for
    the other's answer: what is the agent told, and how soon?"""
    got = {}
    bad = 0

    def go(t):
        if t.step == 0:
            got["t0"] = time.time()
            return agent("ask", "%s @slow %s" % (got["id"], t.args))
        got["dt"] = time.time() - got["t0"]
        got["r"] = t.results[-1][:200]
        return "told"

    def slow(t):
        got["started"] = time.time()
        time.sleep(4)
        return "ANSWER"
    rig = Rig({"go": go, "slow": slow, "hi": lambda t: "hi"}, out)
    try:
        a, b, tap, _ = pair(rig)

        def lent():
            l = a.cmd("cat /mnt/toolctl/agents/ctl", 20)
            return "NO ANSWER" if l is None else l.strip()
        for what in o.get("what", "nothing,delay,flip,cut,stall,kill").split(","):
            got.clear()
            got["id"] = (lent().split() or ["1"])[0]
            s = a.session()
            f = a.put("g", "@go " + what)
            a.cmd("cat %s > /mnt/veltro/%s/input" % (f, s))
            t = time.time()
            while "started" not in got and time.time() - t < 20:
                time.sleep(0.05)
            time.sleep(1)
            if what == "delay":
                tap.delay = 0.3
            elif what == "flip":
                tap.flip = True
            elif what == "cut":
                tap.cut()
            elif what == "stall":
                tap.stalled = True
            elif what == "kill":
                b.kill()
            t = time.time()
            lim = int(o.get("secs", 60))
            while "r" not in got and time.time() - t < lim:
                time.sleep(0.1)
            if what in ("flip", "cut", "kill") and not ("r" in got and got["dt"] < 15 and "error" in got["r"]):
                bad += 1
            say("%-8s %s: %r" % (what, "told after %.1fs" % got["dt"] if "r" in got else "NOT TOLD in %ds" % lim, got.get("r")))
            if "r" not in got:
                t = time.time()
                a.cmd("echo cancel > /mnt/veltro/%s/ctl" % s, 60)
                st = a.cmd("cat /mnt/veltro/%s/text > /dev/null; cat /mnt/veltro/%s/status" % (s, s), 60)
                say("         cancelled: the turn ends in %.1fs, status %r" % (time.time() - t, st))
            say("         agents then: %r" % lent())
            # is the rest of a working?
            s2 = a.session()
            ok, dt = a.ask(s2, "@hi", 30)
            say("         another session answers: %s in %.1fs" % (ok, dt))
            bad += not ok
            tap.delay, tap.flip, tap.stalled = 0, False, False
            if what in ("cut", "flip", "stall") and "/n/peer" not in lent():
                t = time.time()
                r = a.cmd("unmount /n/peer >[2] /dev/null; echo done", 30)
                r = a.mount(tap, secs=60)
                say("         mounted and lent again in %.1fs: %r %r" % (time.time() - t, r, lent()))
        say("faults", a.faults(), b.faults())
    finally:
        rig.close()
    return bad


@experiment
def crowd(o, out):
    """K machines, each lent the same agent machine, all asking at once."""
    per = int(o.get("per", 20))
    wrong = []

    def go(t):
        n = t.args.strip()
        if t.results and "FOR %s.%d." % (n, t.step - 1) not in t.results[-1]:
            wrong.append((n, t.step, t.results[-1][:140]))
        return agent("ask", "1 @who %s.%d" % (n, t.step)) if t.step < per else "FINISHED"
    rig = Rig({"go": go, "who": lambda t: "FOR %s." % t.args.strip()}, out)
    try:
        rig.mkkeys()
        b = Machine(rig, "hub", heap="1024m")
        b.start()
        b.stack()
        tap = b.serve()
        cl = []
        for k in [int(x) for x in o.get("k", "1,2,4,8,16").split(",")]:
            while len(cl) < k:
                m = Machine(rig, "c%d" % len(cl), heap="256m")
                m.start()
                m.stack()
                m.mount(tap)
                if "/n/peer" not in (m.cmd("cat /mnt/toolctl/agents/ctl") or ""):
                    say(m.name, "NOT LENT", m.log()[-300:])
                m.sid = m.session()
                cl.append(m)
            res = {}

            def one(m):
                res[m.name] = m.ask(m.sid, "@go %s" % m.name, 300)
            t = time.time()
            ths = [threading.Thread(target=one, args=(m,)) for m in cl]
            for x in ths:
                x.start()
            for x in ths:
                x.join()
            dt = time.time() - t
            fin = sum("FINISHED" in m.answer(m.sid) for m in cl)
            say("%2d machines: %d finished in %.1fs, %.1f answers/s, wrong %d %s; hub %s faults %s" % (
                k, fin, dt, k * per / dt, len(wrong), wrong[:2], b.counts(), b.faults()))
            if fin < k:
                break
    finally:
        rig.close()


@experiment
def soak(o, out):
    """For SECS, rounds of sessions at once on a machine lent another's
    agent, each with work of a random kind: messages of random sizes to the
    lent agent, agents made, asked and closed or left, files read, turns
    cancelled at a random moment, limits changed; now and then the link is
    cut in the middle.  Every answer is checked, and between rounds what
    each machine holds."""
    secs, wide = int(o.get("secs", 600)), int(o.get("wide", 6))
    seed = int(o.get("seed", time.time()))
    rnd = random.Random(seed)
    wrong, errs = [], {}
    st = {"lent": "1", "cut": False, "n": 0}

    def note(t, r):
        k = re.sub(r"\d+", "N", r[:70])
        errs[k] = errs.get(k, 0) + 1

    def far(t):
        n, tok, seed_ = t.args.split()
        r = random.Random(int(seed_))
        sizes = [r.choice((1, 80, 3000, 8190, 20000)) for _ in range(int(n))]
        if t.results:
            i, res = t.step - 1, t.results[-1]
            want = "GOT %s.%d %d" % (tok, i, sizes[i])
            if want not in res:
                if "error" in res[:200]:
                    note(t, res)
                    return "FINISHED with an error"
                wrong.append((want, res[:200]))
        if t.step < len(sizes):
            return agent("ask", "%s @take %s.%d\n%s" % (st["lent"], tok, t.step, "x" * sizes[t.step]))
        return "FINISHED"

    def take(t):
        x = t.whole[t.whole.index("\n") + 1:] if "\n" in t.whole else ""
        return "GOT %s %d" % (t.args.strip(), len(re.match("x*", x).group(0)))

    def kids(t):
        n, leave, tok = t.args.split()
        n = int(n)
        if t.step == 0:
            return [agent("new", "tools=read") for _ in range(n)]
        ids = re.findall(r"agent (\d+) made", "\n".join(t.results))
        if len(ids) < n:
            note(t, next((r for r in t.results if "error" in r), "no agent"))
        if not ids:
            return "FINISHED with none"
        if t.step == 1:
            return [agent("ask", "%s @who %s.%s" % (i, tok, i)) for i in ids]
        if t.step == 2:
            for i in ids:
                if "I AM %s.%s." % (tok, i) not in "\n".join(t.results):
                    wrong.append((tok, i, t.results[-1][:200]))
            if leave == "0":
                return [agent("close", i) for i in ids]
        return "FINISHED"

    def files(t):
        n, tok = t.args.split()
        if t.results and tok not in t.results[-1]:
            wrong.append((tok, t.results[-1][:200]))
        return call("read", {"path": "/usr/s/w" + tok}) if t.step < int(n) else "FINISHED"

    def slow(t):
        time.sleep(0.5)
        return agent("ask", "%s @who %d" % (st["lent"], t.step)) if t.step % 2 else call("read", {"path": "/usr/s/key"})
    rig = Rig({"far": far, "take": take, "kids": kids, "files": files, "slow": slow,
               "who": lambda t: "I AM %s." % t.args.strip()}, out)
    bad = 0
    seen = []
    try:
        a, b, tap, _ = pair(rig)
        say("seed", seed)
        end, last, rounds, cuts, unfinished = time.time() + secs, 0, 0, 0, 0
        while time.time() < end and not bad:
            rounds += 1
            work = []
            for i in range(rnd.randint(1, wide)):
                sid, tok = a.session(), "t%dq%d" % (rounds, i)
                k = rnd.choice(("far", "far", "kids", "kids", "files", "slow"))
                w = {"far": "%d %s %d" % (rnd.randint(1, 8), tok, rnd.randrange(1 << 30)),
                     "kids": "%d %d %s" % (rnd.randint(1, 4), rnd.randint(0, 1), tok),
                     "files": "%d %s" % (rnd.randint(1, 12), tok), "slow": tok}[k]
                a.put("w" + tok, "@%s %s\n" % (k, w))
                work.append((sid, tok, k))
            lim = rnd.choice((0, 0, 0, 16, 24, 12))
            c = "; ".join("cat /usr/s/w%s > /mnt/veltro/%s/input" % (tok, sid) for sid, tok, _ in work)
            if lim:
                c += "; echo limit agents %d > /mnt/toolctl/ctl" % lim
            if a.cmd(c, 60) is None:
                say("the shell did not come back from starting round", rounds)
                bad = 1
                break
            cut = rnd.random() < float(o.get("cut", 0.03))
            if cut:
                cuts += 1
                time.sleep(rnd.random() * 2)
                tap.cut()
            sl = [w for w in work if w[2] == "slow"]
            if sl:
                time.sleep(rnd.random() * 3)
                a.cmd("; ".join("echo cancel > /mnt/veltro/%s/ctl" % w[0] for w in sl), 60)
            r = a.cmd("; ".join("cat /mnt/veltro/%s/text > /usr/s/out.%s" % (w[0], w[0]) for w in work), 90)
            if r is None:
                say("round %d not finished in 90s: %s; cut %s" % (rounds, work, cut))
                bad = 1
                break
            for sid, tok, k in work:
                x = a.answer(sid)
                if k != "slow" and "FINISHED" not in x:
                    unfinished += 1
                    if not cut:
                        wrong.append((tok, k, x[-200:]))
            a.cmd("; ".join("echo close > /mnt/veltro/%s/ctl" % w[0] for w in work), 60)
            for sid, tok, _ in work:
                for f in ("w" + tok, "out." + sid):
                    try:
                        os.unlink(a.root + "/usr/s/" + f)
                    except OSError:
                        pass
            if cut:
                a.cmd("unmount /n/peer >[2] /dev/null", 60)
                a.mount(tap)
                l = a.cmd("cat /mnt/toolctl/agents/ctl", 60) or ""
                m = re.search(r"^(\d+) \w+ /n/peer", l, re.M)
                if not m:
                    say("not lent again after a cut: %r" % l)
                    bad = 1
                    break
                st["lent"] = m.group(1)
            if wrong:
                bad = 1
            if time.time() - last > float(o.get("every", 60)):
                last = time.time()
                time.sleep(3)
                ca, cb = a.counts(), b.counts()
                seen.append((time.time(), ca, cb))
                say("round %d, %d requests, %d cuts; a %s b %s; errors told %s" % (rounds, rig.model.n, cuts, ca, cb, sum(errs.values())))
        say("wrong %d %s; unfinished %d (link cut); errors told: %s" % (len(wrong), wrong[:3], unfinished, errs))
        # the lending's own session and no other
        time.sleep(2)
        n = len(re.findall(r"^/mnt/veltro/\d+", b.cmd("ls -d /mnt/veltro/*", 60) or "", re.M))
        if n > 1:
            say("sessions left on the far machine:", n)
            bad = 1
        say("left:", a.cmd("cat /mnt/toolctl/agents/ctl; ls /mnt/veltro; ls '#s' | wc -l", 60), b.cmd("ls /mnt/veltro; ls '#s' | wc -l", 60))
        say("tmp dirs", [sum(len(d) for _, d, _ in os.walk(m.root + "/tmp")) for m in (a, b)],
            "files", [sum(len(f) for _, _, f in os.walk(m.root + "/tmp")) for m in (a, b)])
        fa = a.faults() + b.faults()
        say("faults", fa)
        bad = bad or bool(fa)
        # the first third warms up; is the last more than it?
        if len(seen) >= 6:
            i = len(seen) // 3
            for m in (1, 2):
                g = {k: seen[-1][m][k] - seen[i][m][k] for k in seen[-1][m]}
                say("%s since sample %d of %d: %s" % ("ab"[m - 1], i + 1, len(seen), g))
    finally:
        rig.close()
    return bad


def main():
    a = sys.argv[1:]
    out = None
    if a and a[0] == "-o":
        out, a = a[1], a[2:]
    if not a or a[0] not in EXP:
        print(__doc__ + "\n\nExperiments:")
        for k, f in EXP.items():
            print("  %-10s %s" % (k, " ".join(f.__doc__.split())))
        sys.exit(2)
    o = dict(x.split("=", 1) if "=" in x else (x, "1") for x in a[1:])
    r = EXP[a[0]](o, out)
    sys.exit(1 if r else 0)


if __name__ == "__main__":
    # stopped by timeout(1): the machines go with it
    signal.signal(signal.SIGTERM, lambda *a: sys.exit(143))
    main()
