#!/usr/bin/env python3
# benchsum.py bench.tsv - summarise charon_toolbench's lines: per page,
# webfetch's one call against charon's navigate + read, cold (first
# call) and warm (the rest), median and worst, in milliseconds.
import statistics
import sys
import urllib.parse
from collections import defaultdict

rows = defaultdict(list)	# (page, tool-step) -> [ms...]
size = {}
errs = []
for line in open(sys.argv[1], errors="replace"):
    p = line.rstrip("\n").split("\t")
    if len(p) < 6:
        continue
    tool, url, step, ms, nbytes, first = p[0], p[1], p[2], int(p[3]), int(p[4]), p[5]
    page = urllib.parse.urlsplit(url).path
    rows[(page, tool + ":" + step)].append(ms)
    if step in ("fetch", "read"):
        size[(page, tool)] = nbytes
    if first.startswith("error"):
        errs.append(line.strip())

pages = sorted({k[0] for k in rows}, key=lambda s: (len(s), s))
print("%-11s %-9s %8s %8s %8s %8s %9s" % ("page", "tool", "cold", "median", "worst", "bytes", "x fetch"))
for pg in pages:
    wf = rows.get((pg, "webfetch:fetch"), [])
    nav = rows.get((pg, "charon:navigate"), [])
    rd = rows.get((pg, "charon:read"), [])
    ch = [a + b for a, b in zip(nav, rd)]
    wmed = statistics.median(wf[1:]) if len(wf) > 1 else None
    for name, xs, key in (("webfetch", wf, "webfetch"), ("charon", ch, "charon")):
        if not xs:
            continue
        warm = xs[1:] or xs
        med = statistics.median(warm)
        ratio = ("%.1f" % (med / wmed)) if wmed else "-"
        print("%-11s %-9s %8d %8.0f %8d %8s %9s" % (pg, name, xs[0], med, max(warm), size.get((pg, key), "-"), ratio))
    if nav:
        print("%-11s %-9s %8d %8.0f %8d" % ("", " navigate", nav[0], statistics.median(nav[1:] or nav), max(nav[1:] or nav)))
        print("%-11s %-9s %8d %8.0f %8d" % ("", " read", rd[0], statistics.median(rd[1:] or rd), max(rd[1:] or rd)))
if errs:
    print("\nerrors:")
    for e in errs[:10]:
        print("  " + e)
