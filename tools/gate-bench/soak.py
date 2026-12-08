#!/usr/bin/env python3
"""Soak a gate on the real CLI (tools/gate-bench/CAMPAIGN.md, T2.8): N
conversations of three turns, W at a time, more than the gate keeps, so
conversations are evicted and replayed as they go.  After, the gate must
hold no busy conversation or held turn, no more CLI processes than it
keeps, and its memory must be near where it was after warming up.

    soak.py claude [N W MODEL]
    soak.py codex CODEX_HOME [N W MODEL]

Uses live.py's Gate.  Prints one line per conversation and a summary."""

import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
KIND = sys.argv[1]
rest = sys.argv[3:] if KIND == "codex" else sys.argv[2:]
N = int(rest[0]) if len(rest) > 0 else 24
W = int(rest[1]) if len(rest) > 1 else 4
MODEL = rest[2] if len(rest) > 2 else ("haiku" if KIND == "claude" else "default")
sys.argv = [sys.argv[0], KIND] + ([sys.argv[2]] if KIND == "codex" else []) + [MODEL]
import live  # noqa: E402


def rss(pid):
    try:
        for line in open("/proc/%d/status" % pid):
            if line.startswith("VmRSS:"):
                return int(line.split()[1])
    except OSError:
        pass
    return 0


def main():
    keep = 4
    var = "CLAUDE_GATE_SESSION_MAX" if KIND == "claude" else "CODEX_GATE_THREAD_MAX"
    g = live.Gate(**{var: keep})
    words = ["ALDER", "BIRCH", "CEDAR", "DAMSON", "ELDER", "FIR", "GORSE", "HAZEL",
             "IVY", "JUNIPER", "KALE", "LARCH", "MAPLE", "NETTLE", "OAK", "PINE"]
    errs, done = [], []
    sem = threading.Semaphore(W)
    lock = threading.Lock()

    def conv(i):
        with sem:
            word = words[i % len(words)] + str(i)
            m = [{"role": "system", "content": live.SYS + " soak %d" % i},
                 {"role": "user", "content": "Remember the code %s. Reply OK." % word}]
            t0 = time.time()
            try:
                for turn in range(3):
                    st, b = g.post(live.req(m))
                    if st != 200:
                        raise RuntimeError("turn %d: %s %s" % (turn, st, str(b)[:200]))
                    a = b["choices"][0]["message"]["content"] or ""
                    if turn == 2 and word not in a.upper():
                        raise RuntimeError("forgot %s: %r" % (word, a[:80]))
                    m += [{"role": "assistant", "content": a},
                          {"role": "user", "content":
                           "Say BEEP." if turn == 0 else "What was the code? Just the code."}]
                with lock:
                    done.append(i)
                    print("conv %2d ok %.1fs" % (i, time.time() - t0), flush=True)
            except Exception as e:  # noqa: BLE001
                with lock:
                    errs.append("conv %d: %s" % (i, e))
                    print("conv %2d FAILED %s" % (i, e), flush=True)

    # Warm up, then measure the gate's memory as the baseline.
    conv(N)
    if errs:
        sys.exit("soak: the warm-up failed: %s" % errs[0])
    done.clear()
    base = rss(g.proc.pid)
    t0 = time.time()
    ts = [threading.Thread(target=conv, args=(i,)) for i in range(N)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    time.sleep(10)
    h = g.health()
    after = rss(g.proc.pid)
    clis = live.clis(g)
    print("soak %s: %d/%d conversations, %d errors, %.0fs; health %s; CLI processes %d; "
          "gate RSS %d KB -> %d KB; tokens %s"
          % (KIND, len(done), N, len(errs), time.time() - t0,
             {k: h.get(k) for k in ("conversations", "busy", "held_turns")},
             len(clis), base, after, live.TOKENS), flush=True)
    bad = []
    if errs:
        bad.append("%d conversations failed" % len(errs))
    if h.get("busy") or h.get("held_turns"):
        bad.append("busy or held after the soak")
    if h.get("conversations", 0) > keep:
        bad.append("more conversations kept than the limit")
    if KIND == "claude" and len(clis) > keep:
        bad.append("%d CLI processes for %d kept" % (len(clis), keep))
    if after > base * 1.5 + 20000:
        bad.append("gate memory grew %d KB -> %d KB" % (base, after))
    if "Traceback" in g.log():
        bad.append("traceback in the gate's log")
    g.stop()
    if bad:
        live.fail("soak: " + "; ".join(bad))
    live.ok("soak: %d conversations of 3 turns, %d at a time, through a gate keeping %d"
            % (N, W, keep))


if __name__ == "__main__":
    main()
