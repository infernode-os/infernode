#!/usr/bin/env python3
#
# run.py - the Veltro+Charon agent grind: each scenario of scenarios.py
# given to a real model through the whole stack, scored by what reached
# the site, and timed.
#
#   site.py  <-- Charon (wm/charon -h, /mnt/charon) <-- charon tool
#                                                      (tools9p) <-- veltrosrv
#   claude-gate (Claude CLI) <-- relay.py (timing) <-- llmsrv -b openai
#
# One emulator per scenario, so no state (cookies, history, a session's
# memory) carries from one task to the next.  Approvals (a form POST, the
# gate in veltrosrv) are all allowed and logged: what the agent tried is
# scored, as a person approving everything would see it.
#
#   tests/charon/agent/run.py [-m haiku|sonnet|opus] [-t charon]
#       [--scripts on|off] [-o s01,s04] [--tag name] [--mock]
#
# Needs: emu built (emu/Linux/o.emu), dis built, python3 with aiohttp and
# claude-agent-sdk (tools/claude-gate/requirements.txt), and the Claude
# CLI signed in, or CLAUDE_CODE_OAUTH_TOKEN in ~/.config/claude-gate/env.
# The site is reached at BENCH_ADDR (default 11.22.33.44, aliased on lo)
# so that webfetch, which refuses private addresses, can be compared.
# Results: tmp/agentgrind/<tag>/{results.jsonl, summary.txt, <id>/...}.
#
import argparse
import json
import os
import signal
import subprocess
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "../../.."))
sys.path.insert(0, HERE)

ap = argparse.ArgumentParser()
ap.add_argument("-m", "--model", default="sonnet")
ap.add_argument("-t", "--tools", default="charon")
ap.add_argument("--scripts", default="off")
ap.add_argument("-o", "--only", default="")
ap.add_argument("--tag", default="")
ap.add_argument("--mock", action="store_true")
ap.add_argument("--set", default="site", help="site (scenarios.py, the local site) or research (research.py, the live web)")
ap.add_argument("--brave", default="", help="a file holding a Brave Search key, put in the emulator's factotum for websearch")
ap.add_argument("--grant", default="", help="paths granted to the agent's tools, as tools9p -p takes them (e.g. /mnt/charon:rw)")
ap.add_argument("--timeout", type=int, default=420)
ap.add_argument("--addr", default=os.environ.get("BENCH_ADDR", "11.22.33.44"))
args = ap.parse_args()
if args.set == "research":
    from research import SCENARIOS  # noqa: E402
    if "BENCH_ADDR" not in os.environ:
        args.addr = "127.0.0.1"	# the site is not used: no alias needed
else:
    from scenarios import SCENARIOS  # noqa: E402

tag = args.tag or "%s-%s%s-js%s" % (args.model, args.tools.replace(",", "+"), "-grant" if args.grant else "", args.scripts)
W = os.path.join(ROOT, "tmp/agentgrind", tag)
os.makedirs(W, exist_ok=True)
EMU = os.environ.get("EMU", os.path.join(ROOT, "emu/%s/o.emu" % ("MacOSX" if sys.platform == "darwin" else "Linux")))
SITE_PORT = 22000 + os.getpid() % 3000
GATE_PORT = 11535 + os.getpid() % 200
RELAY_PORT = GATE_PORT + 300
# the Claude CLI will not run bypassPermissions as root: as root, the gate
# is run as this user (its ~/.config/claude-gate/env holds the token)
GATE_USER = os.environ.get("GATE_USER", "gate")
SITELOG = os.path.join(W, "site.jsonl")
RELAYLOG = os.path.join(W, "relay.jsonl")
procs = []


def stop_all(*a):
    for p in procs:
        try:
            p.kill()
        except Exception:
            pass
    sys.exit(1)


signal.signal(signal.SIGINT, stop_all)
signal.signal(signal.SIGTERM, stop_all)


def gate_env():
    # a clean environment: the gate's CLI must not take the settings of
    # whatever Claude session started the run (its base URL, its own login)
    keep = ("PATH", "HOME", "LANG", "HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy",
            "NO_PROXY", "no_proxy", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "REQUESTS_CA_BUNDLE")
    env = {k: os.environ[k] for k in keep if k in os.environ}
    envf = os.path.expanduser("~/.config/claude-gate/env")
    if os.path.exists(envf):
        for line in open(envf):
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip("'\"")
    env["CLAUDE_GATE_PORT"] = str(GATE_PORT)
    if os.geteuid() == 0 and GATE_USER:
        # the CLI refuses bypassPermissions as root; the gate runs as GATE_USER,
        # with that user's home, token file and a copy of the CA bundle
        home = os.path.expanduser("~" + GATE_USER)
        env["HOME"] = home
        envf = os.path.join(home, ".config/claude-gate/env")
        for line in open(envf):
            if "=" in line and not line.startswith("#"):
                k, v = line.strip().split("=", 1)
                env[k] = v
        for k in ("NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "REQUESTS_CA_BUNDLE"):
            if os.path.exists(os.path.join(home, "ca-bundle.crt")):
                env[k] = os.path.join(home, "ca-bundle.crt")
    if args.mock:
        env["CLAUDE_GATE_MOCK"] = "1"
    return env


def up(url, n=600):
    for _ in range(n):
        try:
            urllib.request.urlopen(url, timeout=1)
            return True
        except Exception:
            time.sleep(0.2)
    return False


def lines(path):
    if not os.path.exists(path):
        return []
    out = []
    for l in open(path, errors="replace"):
        try:
            out.append(json.loads(l))
        except Exception:
            pass
    return out


def answer_of(text):
    # the last "== veltro" message of the conversation
    blocks = text.split("\n== ")
    for b in reversed(blocks):
        b = b[3:] if b.startswith("== ") else b
        if b.startswith("veltro"):
            return b.split("\n", 1)[1].strip() if "\n" in b else ""
    return ""


RC = r"""load std
bind -a '#I' /net
ndb/cs
o=/tmp/agentgrind/{tag}/{id}
wm/charon -h about:blank >[2] $o/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 {{ if {{! ftest -e '#scharon/fs'}} {{ sleep 1 }} }}
mount -A '#scharon/fs' /mnt/charon
echo scripts {scripts} > /mnt/charon/ctl
{brave}llmsrv -b openai -u http://127.0.0.1:{relay}/v1 -M {model} >[2] $o/llmsrv.err &
sleep 1
/dis/veltro/tools9p.dis {tools} >[2] $o/tools9p.err &
sleep 2
/dis/veltro/veltrosrv.dis
s=/mnt/veltro/`{{cat /mnt/veltro/new}}
fn approver {{
	while {{}} {{
		a=`{{cat $s/approve}}
		if {{~ $#a 0}} {{ sleep 1 }} {{
			echo $a >> $o/approve
			echo allow ${{hd $a}} > $s/approve
		}}
	}}
}}
approver &
echo TASKSTART
cat $o/task > $s/input
cat $s/text > /dev/null
echo TASKEND
cat $s/text > $o/text
cat $s/log > $o/log
cat /mnt/charon/url > $o/finalurl
echo RUNDONE
"""


def run_one(sid, what, task, check):
    d = os.path.join(W, sid)
    os.makedirs(d, exist_ok=True)
    for f in ("approve", "text", "log", "finalurl", "emu.log"):
        try:
            os.remove(os.path.join(d, f))
        except FileNotFoundError:
            pass
    base = "http://%s:%d" % (args.addr, SITE_PORT)
    taskt = task.format(B=base)
    open(os.path.join(d, "task"), "w").write(taskt + "\n")
    brave = ""
    if args.brave:
        # the key's file copied where the emulator reads it, given to its
        # factotum, and removed: websearch asks factotum, never a file
        kf = os.path.join(d, "brave.key")
        k = open(args.brave).read().strip()
        with open(os.open(kf, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            f.write("key proto=pass service=brave user=brave !password=%s\n" % k)
        brave = "cat $o/brave.key > /mnt/factotum/ctl\nrm $o/brave.key\n"
    rc = RC.format(tag=tag, id=sid, scripts=args.scripts, relay=RELAY_PORT, model=args.model, brave=brave,
                   tools=" ".join(["-p " + g for g in args.grant.split(",") if g] + args.tools.split(",")))
    open(os.path.join(d, "run.rc"), "w").write(rc)
    nsite, nrelay = len(lines(SITELOG)), len(lines(RELAYLOG))
    emu = subprocess.Popen([EMU, "-c1", "-pheap=512m", "-pmain=512m", "-pimage=512m", "-r" + ROOT,
                            "sh", "-l", "/tmp/agentgrind/%s/%s/run.rc" % (tag, sid)],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                           env=dict(os.environ, SDL_VIDEODRIVER="dummy", OPENAI_API_KEY="unused"))
    procs.append(emu)
    tstart = tend = None
    deadline = time.time() + args.timeout
    log = open(os.path.join(d, "emu.log"), "w")
    os.set_blocking(emu.stdout.fileno(), False)
    buf = b""
    done = False
    while time.time() < deadline and not done:
        try:
            chunk = emu.stdout.read()
        except Exception:
            chunk = None
        if chunk:
            buf += chunk
            while b"\n" in buf:
                l, buf = buf.split(b"\n", 1)
                s = l.decode("utf-8", "replace")
                log.write(s + "\n")
                if s.strip() == "TASKSTART":
                    tstart = time.time()
                elif s.strip() == "TASKEND":
                    tend = time.time()
                elif s.strip() == "RUNDONE":
                    done = True
        elif emu.poll() is not None:
            break
        else:
            time.sleep(0.05)
    timedout = not done
    emu.kill()
    emu.wait()
    log.close()
    procs.remove(emu)

    def rd(f):
        p = os.path.join(d, f)
        return open(p, errors="replace").read() if os.path.exists(p) else ""
    text = rd("text")
    ans = answer_of(text)
    asked = [l for l in rd("approve").splitlines() if l.strip()]
    reqs = lines(SITELOG)[nsite:]
    model = lines(RELAYLOG)[nrelay:]
    ok, note = check(reqs, ans, asked)
    t9err = rd("tools9p.err")
    if "tools9p:" in t9err and ("not grantable" in t9err or "usage" in t9err or "invalid" in t9err):
        ok, note = False, "SETUP: " + t9err.strip().splitlines()[0]
    calls = [t for m in model for t in m["tools"]]
    mtime = sum(m["t1"] - m["t0"] for m in model)
    wall = (tend - tstart) if tstart and tend else None
    u = [m.get("usage") or {} for m in model]
    tok_in = sum((x.get("gate") or {}).get("input_tokens", 0) + (x.get("gate") or {}).get("cache_read_input_tokens", 0)
                 + (x.get("gate") or {}).get("cache_creation_input_tokens", 0) for x in u)
    tok_out = sum(x.get("completion_tokens", 0) for x in u)
    res = {"id": sid, "what": what, "ok": bool(ok) and not timedout, "note": note, "timedout": timedout,
           "wall": round(wall, 1) if wall else None, "model_s": round(mtime, 1),
           "other_s": round(wall - mtime, 1) if wall else None, "model_calls": len(model),
           "tool_calls": len(calls), "calls": [c[0] + " " + c[1] for c in calls],
           "tokens_in": tok_in, "tokens_out": tok_out, "site_requests": len(reqs),
           "asked": asked, "answer": ans[:600]}
    with open(os.path.join(W, "results.jsonl"), "a") as f:
        f.write(json.dumps(res) + "\n")
    print("%-4s %-4s wall=%-6s model=%-6s other=%-6s calls=%-3s %s" % (
        sid, "PASS" if res["ok"] else ("TIME" if timedout else "FAIL"), res["wall"], res["model_s"],
        res["other_s"], res["tool_calls"], note), flush=True)
    return res


def ensure_addr():
    # the public-range alias webfetch needs (see the header); made again
    # if missing, where we may (a restarted container loses it)
    if args.addr == "127.0.0.1" or not any(os.access(os.path.join(p, "ip"), os.X_OK) for p in os.environ.get("PATH", "").split(":")):
        return
    out = subprocess.run(["ip", "-o", "addr", "show", "lo"], capture_output=True, text=True).stdout
    if args.addr not in out and args.addr != "127.0.0.1":
        subprocess.run(["ip", "addr", "add", args.addr + "/32", "dev", "lo"])


def main():
    ensure_addr()
    site = subprocess.Popen([sys.executable, "-I", os.path.join(HERE, "site.py"), str(SITE_PORT), SITELOG])
    procs.append(site)
    pre = ["runuser", "-u", GATE_USER, "--"] if os.geteuid() == 0 and GATE_USER and not args.mock else []
    gate = subprocess.Popen(pre + [sys.executable, os.path.join(ROOT, "tools/claude-gate/claude_gate.py")],
                            env=gate_env(), stdout=open(os.path.join(W, "gate.log"), "a"), stderr=subprocess.STDOUT,
                            cwd="/tmp")
    procs.append(gate)
    relay = subprocess.Popen([sys.executable, os.path.join(HERE, "relay.py"), "http://127.0.0.1:%d" % GATE_PORT,
                              str(RELAY_PORT), RELAYLOG], stdout=open(os.path.join(W, "relay.log"), "a"),
                             stderr=subprocess.STDOUT)
    procs.append(relay)
    for name, url in (("site", "http://%s:%d/" % (args.addr, SITE_PORT)),
                      ("gate", "http://127.0.0.1:%d/health" % GATE_PORT),
                      ("relay", "http://127.0.0.1:%d/v1/models" % RELAY_PORT)):
        if not up(url):
            print(name, "did not come up at", url, "; see", W)
            stop_all()
    only = set(x for x in args.only.split(",") if x)
    out = []
    for sid, what, task, check in SCENARIOS:
        if only and sid not in only or not only and sid.startswith("m"):
            continue
        out.append(run_one(sid, what, task, check))
    n = sum(1 for r in out if r["ok"])
    print("%s: %d/%d passed" % (tag, n, len(out)))
    for p in procs:
        p.kill()


main()
