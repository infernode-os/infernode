#!/usr/bin/env python3
# summary.py TAG... - one line per run of tmp/agentgrind/<tag>/results.jsonl
# (passed, wall, model and other time, model and tool calls, tokens), then
# per scenario the wall time and calls of each run side by side.
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
runs = {}
for t in sys.argv[1:]:
    p = os.path.join(ROOT, "tmp/agentgrind", t, "results.jsonl")
    if os.path.exists(p):
        rs = {}
        for l in open(p):
            r = json.loads(l)
            rs[r["id"]] = r	# the last run of a scenario
        runs[t] = rs
print("%-26s %6s %7s %7s %7s %6s %6s %9s %7s" % ("run", "pass", "wall", "model", "other", "mcalls", "tools", "tok-in", "tok-out"))
for t, rs in runs.items():
    v = list(rs.values())
    sm = lambda f: sum((r.get(f) or 0) for r in v)
    print("%-26s %3d/%-2d %7.1f %7.1f %7.1f %6d %6d %9d %7d" % (t, sum(r["ok"] for r in v), len(v), sm("wall"), sm("model_s"),
          sm("other_s"), sm("model_calls"), sm("tool_calls"), sm("tokens_in"), sm("tokens_out")))
ids = sorted({i for rs in runs.values() for i in rs})
print()
print("%-5s" % "id" + "".join(" %-24s" % t[:24] for t in runs))
for i in ids:
    row = "%-5s" % i
    for t, rs in runs.items():
        r = rs.get(i)
        row += " %-24s" % ("-" if r is None else "%s %5.1fs %2dc" % ("PASS" if r["ok"] else "FAIL", r["wall"] or 0, r["tool_calls"]))
    print(row)
