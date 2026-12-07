#!/usr/bin/env python3
"""tools/manindex.py [-n] [section ...]

Add to man/<section>/INDEX the pages it does not list.  INDEX maps a name to
the page that documents it, one "name page" a line; man(1) searches it
before trying a file of the name asked for, and wm/man lists a section from
it alone, so a page missing from it is not in wm/man's list.  Each missing
page gets a line for its file name and one for each name in its NAME
section (the words before "\\-", a "module:" prefix included).  Lines
already there are kept as they are, in their order; new ones go at the end.

-n: write nothing; print what would be added and exit 1 if anything would.
"""
import os, re, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

def names(path):
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return []
    m = re.search(r"^\.SH NAME\s*\n(.*?)(?=^\.SH )", text, re.S | re.M)
    if not m:
        return []
    out = []
    for line in m.group(1).splitlines():
        if line.startswith("."):
            continue
        head = line.split("\\-")[0]
        for w in re.split(r"[,:\s]+", head.replace("\\", "")):
            w = w.strip().lower()
            if w and re.fullmatch(r"[a-z0-9_.+-]+", w):
                out.append(w)
    return out

def section(sec, dry):
    d = os.path.join(ROOT, "man", sec)
    idx = os.path.join(d, "INDEX")
    if not os.path.isfile(idx):
        return []
    lines = open(idx).read().splitlines()
    pages = {l.split()[1] for l in lines if len(l.split()) == 2}
    have = set(lines)
    add = []
    for f in sorted(os.listdir(d)):
        if f in ("INDEX", "INDEX.html") or f in pages or f.startswith("."):
            continue
        if not os.path.isfile(os.path.join(d, f)):
            continue
        ents = [f] + names(os.path.join(d, f))
        for n in dict.fromkeys(ents):
            l = "%s %s" % (n, f)
            if l not in have:
                add.append(l); have.add(l)
    if add and not dry:
        with open(idx, "a") as o:
            o.write("".join(l + "\n" for l in add))
    return ["man/%s/INDEX: %s" % (sec, l) for l in add]

def main():
    a = sys.argv[1:]
    dry = "-n" in a
    secs = [s for s in a if s != "-n"] or sorted(
        (s for s in os.listdir(os.path.join(ROOT, "man")) if s.isdigit()), key=int)
    added = []
    for s in secs:
        added += section(s, dry)
    for l in added:
        print(l)
    if dry and added:
        print("%d INDEX lines missing: run tools/manindex.py" % len(added), file=sys.stderr)
        sys.exit(1)

main()
