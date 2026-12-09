#!/usr/bin/env python3
# summarize.py — compare gatebench runs.
#
#   summarize.py base.jsonl sess.jsonl ...
#
# Per run: requests, wall time, the gates' token breakdown, and a cost in
# "input-token equivalents": uncached input 1, cache read 0.1, cache write 2
# (the Claude CLI writes hour-long entries, billed at twice input; -w 1.25
# for five-minute ones), output 5 (-o).  Codex's runs have no cache-write
# figure; theirs is uncached input and cached reads.
#
# -t also prints the turn starts alone (step 0), where a design that replays
# the history and one that keeps the session differ.

import argparse
import json


def load(path):
    return [json.loads(l) for l in open(path) if l.strip()]


def tokens(r):
    u = r.get("usage") or {}
    g = u.get("gate") or {}
    if g:
        return (int(g.get("input_tokens") or 0),
                int(g.get("cache_read_input_tokens") or 0),
                int(g.get("cache_creation_input_tokens") or 0),
                int(g.get("output_tokens") or 0))
    cached = int((u.get("prompt_tokens_details") or {}).get("cached_tokens") or 0)
    return (int(u.get("prompt_tokens") or 0) - cached, cached, 0,
            int(u.get("completion_tokens") or 0))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("runs", nargs="+")
    ap.add_argument("-w", type=float, default=2.0, help="cache write weight")
    ap.add_argument("-o", type=float, default=5.0, help="output weight")
    ap.add_argument("-t", action="store_true", help="turn starts too")
    a = ap.parse_args()
    hdr = "%-14s %4s %7s %8s %9s %8s %8s %10s %10s" % (
        "run", "req", "secs", "input", "cacheread", "cachewr", "output",
        "in-equiv", "+output")
    print(hdr)
    for path in a.runs:
        rs = load(path)
        for label, sel in (("", rs), (" starts", [r for r in rs if r["step"] == 0])):
            if label and not a.t:
                continue
            i = rd = wr = out = 0
            secs = 0.0
            for r in sel:
                ti, tr, tw, to = tokens(r)
                i += ti; rd += tr; wr += tw; out += to
                secs += r["seconds"]
            eq = i + 0.1 * rd + a.w * wr
            name = path.rsplit("/", 1)[-1].replace(".jsonl", "") + label
            print("%-14s %4d %7.1f %8d %9d %8d %8d %10.0f %10.0f" % (
                name, len(sel), secs, i, rd, wr, out, eq, eq + a.o * out))


if __name__ == "__main__":
    main()
