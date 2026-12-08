#!/usr/bin/env python3
"""testcatalogue.py [-n] -- write docs/TEST-CATALOGUE.md from the tests' own words.

Every test in tests/*_test.b, tests/inferno/*.sh and tests/host/*_test.sh
(and .ps1) is listed with the opening paragraph of its header comment.  The
catalogue is made, never edited: change a test's comment and run this again.

-n  write nothing; exit 1 if the catalogue is not what this would write, or
    a test has no header comment to describe it.
"""
import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "docs", "TEST-CATALOGUE.md")
MAX = 400   # characters of a test's description kept

def paragraph(lines):
    """The first paragraph of prose in a run of comment lines."""
    out = []
    for l in lines:
        t = l.strip()
        if not t:
            if out:
                break
            continue
        out.append(t)
    s = " ".join(out)
    return s

def header(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().split("\n")
    body = []
    started = False
    for l in lines[:80]:
        s = l.strip()
        if not started:
            if s.startswith("#!") or s.startswith("implement ") or s == "" or s == "#":
                if s == "#" and started is False and body == []:
                    pass
                continue
            if s.startswith("#"):
                started = True
            else:
                continue
        if not s.startswith("#"):
            break
        body.append(re.sub(r"^#+ ?", "", s))
    name = os.path.basename(path)
    stem = os.path.splitext(name)[0]
    # a first line that only names the file says nothing
    while body and (body[0].strip() == "" or re.fullmatch(r"[\w./-]*%s[\w./]*\s*(--?|—|:)?\s*" % re.escape(stem), body[0].strip()) or body[0].strip() in (name, "tests/" + name, "tests/host/" + name, "tests/inferno/" + name)):
        body.pop(0)
    # "name.b - words" or "name.sh — words": keep the words
    if body:
        body[0] = re.sub(r"^\S*%s\S*\s*(-|—|–|:)\s*" % re.escape(stem), "", body[0])
    d = paragraph(body)
    d = d.replace("|", "\\|")
    if len(d) > MAX:
        d = d[:MAX].rsplit(" ", 1)[0] + " …"
    return d

def tests():
    groups = []
    def ls(d, pat):
        p = os.path.join(ROOT, d)
        return sorted(f for f in os.listdir(p) if re.fullmatch(pat, f))
    groups.append(("Limbo unit tests (`tests/`, run by `/dis/tests/runner.dis`)", "tests", ls("tests", r".*_test\.b")))
    groups.append(("Inferno shell tests (`tests/inferno/`, run by the runner)", "tests/inferno", ls("tests/inferno", r".*\.sh")))
    groups.append(("Host tests (`tests/host/`, run on the host; each in a CI job or in `tests/host/not-in-ci.txt`)", "tests/host", ls("tests/host", r".*_test\.(sh|ps1)")))
    return groups

def render():
    out = ["# Test catalogue", "",
           "Every test in the tree, with the first paragraph of its own header",
           "comment. Made by `tools/testcatalogue.py`; do not edit it by hand.",
           "`tests/host/pieces_test.sh` fails when it is out of date. How to",
           "run the tests: [TESTING.md](TESTING.md); the larger ones and what",
           "each found are described in [CLAUDE.md](../CLAUDE.md)'s table.", ""]
    missing = []
    for title, d, files in tests():
        out += ["## " + title, "", "| Test | What it checks |", "|---|---|"]
        for f in files:
            desc = header(os.path.join(ROOT, d, f))
            if not desc:
                missing.append(d + "/" + f)
                desc = "*(no header comment)*"
            out.append("| [`%s`](../%s/%s) | %s |" % (f, d, f, desc))
        out.append("")
    return "\n".join(out), missing

def main():
    check = "-n" in sys.argv[1:]
    text, missing = render()
    if check:
        cur = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
        rc = 0
        if cur != text:
            print("docs/TEST-CATALOGUE.md is out of date: run tools/testcatalogue.py")
            rc = 1
        for m in missing:
            print("no header comment: " + m)
            rc = 1
        sys.exit(rc)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text)
    print("wrote %s; %d tests with no header comment" % (os.path.relpath(OUT, ROOT), len(missing)))
    for m in missing:
        print("  " + m)

main()
