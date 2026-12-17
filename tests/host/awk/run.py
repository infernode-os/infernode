#!/usr/bin/env python3
"""Conformance tests for InferNode's awk (appl/cmd/awk.b).

Each case is run in the emulator and its standard output and exit status
are compared with what the reference awk (onetrue-awk, "BWK awk") gives for
the same program, input and arguments.  The reference's answers are kept in
expected/, so a run needs no awk on the host; --ref AWK compares with that
awk directly instead, and --update writes expected/ from it.

Suites:
  bwk    onetrue-awk's own testdir programs (bwk/LICENSE): p.* on
         test.countries twice, t.* on test.data, tt.* on td.1.
  cases  programs of our own (cases/NAME.awk), each with optional
         NAME.pre (arguments before -f, one a line), NAME.post (arguments
         after the program, one a line) and NAME.in (standard input;
         /dev/null without it).
  plan9  the same, where InferNode's awk does as Plan 9's awk does and
         onetrue-awk does not.  Their expected output is written by hand
         and --update leaves it alone.

A case that fails and is listed in known-failures is XFAIL; one that fails
and is not listed is FAIL; one that is listed and passes is XPASS, which
also fails the run so that the list only shrinks.  Lines of known-failures
starting "skip" name cases that cannot be compared (they depend on the
host's commands or the clock); they are not run.

Usage: run.py [--emu PATH] [--root DIR] [--ref AWK] [--update]
              [--only REGEX] [--timeout SECS] [--jobs N] [--slow N] [-v]
"""

import argparse
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TIMEOUT_STATUS = "timeout"


def rcquote(s):
    """Quote s for the Inferno shell (rc rules: '' inside quotes)."""
    if s != "" and re.fullmatch(r"[A-Za-z0-9_./:+-]+", s):
        return s
    return "'" + s.replace("'", "''") + "'"


def readlines(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return [l.rstrip("\n") for l in f if l.rstrip("\n") != ""]


class Case:
    def __init__(self, suite, name, prog, pre, post, stdin, files):
        self.suite = suite
        self.name = name
        self.prog = prog          # program file name, in the work directory
        self.pre = pre            # arguments before -f
        self.post = post          # arguments after the program
        self.stdin = stdin        # file name in the work directory, or None
        self.files = files        # source paths copied into the work directory

    @property
    def id(self):
        return self.suite + "/" + self.name


# Suites whose expected output is written by hand, not by onetrue-awk:
# plan9/ is where InferNode's awk does as Plan 9's does and onetrue-awk
# does not (Plan 9's line-wise regular expressions, utf()), checked
# against the Plan 9 source and, where it is not one of its bugs,
# plan9port's awk.
HANDWRITTEN = ("plan9",)


def load_cases():
    cases = []
    bwk = os.path.join(HERE, "bwk")
    for f in sorted(os.listdir(bwk)):
        m = re.fullmatch(r"(p|t|tt)\.(.+)", f)
        if not m or f == "tt.big":
            continue
        data = {"p": ["test.countries", "test.countries"],
                "t": ["test.data"], "tt": ["td.1"]}[m.group(1)]
        files = [os.path.join(bwk, f)] + [os.path.join(bwk, d) for d in set(data)]
        cases.append(Case("bwk", f, f, [], data, None, files))
    for suite in ("cases", "plan9"):
        cd = os.path.join(HERE, suite)
        txt = [os.path.join(cd, f) for f in os.listdir(cd) if f.endswith(".txt")]
        for f in sorted(os.listdir(cd)):
            if not f.endswith(".awk"):
                continue
            n = f[:-4]
            b = os.path.join(cd, n)
            stdin = n + ".in" if os.path.exists(b + ".in") else None
            files = [os.path.join(cd, f)] + txt
            if stdin:
                files.append(b + ".in")
            cases.append(Case(suite, n, f, readlines(b + ".pre"),
                              readlines(b + ".post"), stdin, files))
    return cases


def load_known():
    known, skip = {}, {}
    for line in readlines(os.path.join(HERE, "known-failures")):
        if line.startswith("#"):
            continue
        parts = line.split(None, 2)
        if parts[0] == "skip":
            skip[parts[1]] = parts[2] if len(parts) > 2 else ""
        else:
            known[parts[0]] = line[len(parts[0]):].strip()
    return known, skip


def prepare(case, workroot):
    wd = os.path.join(workroot, case.suite, case.name)
    if os.path.exists(wd):
        shutil.rmtree(wd)
    os.makedirs(wd)
    for src in case.files:
        shutil.copy(src, wd)
    return wd


def normstatus(code):
    if code == TIMEOUT_STATUS:
        return code
    return "0" if code in (0, "", None) else "nonzero"


def run_ref(case, awk, workroot, timeout):
    wd = prepare(case, os.path.join(workroot, "ref"))
    cmd = [awk] + case.pre + ["-f", case.prog] + case.post
    stdin = open(os.path.join(wd, case.stdin), "rb") if case.stdin else subprocess.DEVNULL
    try:
        p = subprocess.run(cmd, cwd=wd, stdin=stdin, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=timeout,
                           env=dict(os.environ, LC_ALL="C.UTF-8"))
        return p.stdout, normstatus(p.returncode), p.stderr
    except subprocess.TimeoutExpired:
        return b"", TIMEOUT_STATUS, b""
    finally:
        if case.stdin:
            stdin.close()


def run_emu(case, emu, root, workroot, timeout, jit):
    wd = prepare(case, os.path.join(workroot, "emu"))
    iwd = "/" + os.path.relpath(wd, root)
    args = " ".join(rcquote(a) for a in case.pre + ["-f", case.prog] + case.post)
    stdin = rcquote(case.stdin) if case.stdin else "/dev/null"
    script = ("cd %s; awk %s < %s > .stdout >[2] .stderr; echo -n $status > .status; "
              "echo halt > /dev/sysctl" % (rcquote(iwd), args, stdin))
    t0 = time.time()
    try:
        subprocess.run([emu, "-c%d" % jit, "-r" + root, "/dis/sh.dis", "-c", script],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=timeout)
    except subprocess.TimeoutExpired:
        return b"", TIMEOUT_STATUS, b"", time.time() - t0
    el = time.time() - t0

    def rd(n):
        try:
            with open(os.path.join(wd, n), "rb") as f:
                return f.read()
        except OSError:
            return None
    out, err, st = rd(".stdout"), rd(".stderr"), rd(".status")
    if st is None:
        return out or b"", "nostatus", err or b"", el
    return out or b"", normstatus(st.decode()), err or b"", el


def expected_paths(case):
    d = os.path.join(HERE, "expected", case.suite)
    return os.path.join(d, case.name + ".out"), os.path.join(d, case.name + ".status")


def load_expected(case):
    o, s = expected_paths(case)
    if not os.path.exists(o):
        return None
    with open(o, "rb") as f:
        out = f.read()
    with open(s) as f:
        st = f.read().strip()
    return out, st


def short(b, n=600):
    s = b.decode("utf-8", "replace")
    return s if len(s) <= n else s[:n] + "...(%d more bytes)" % (len(s) - n)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("ROOT") or
                    os.path.abspath(os.path.join(HERE, "..", "..", "..")))
    ap.add_argument("--emu")
    ap.add_argument("--ref", help="compare with this awk instead of expected/")
    ap.add_argument("--update", action="store_true",
                    help="write expected/ from --ref (onetrue-awk) and stop")
    ap.add_argument("--only", help="regex on suite/name")
    ap.add_argument("--timeout", type=float, default=20)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--jit", type=int, default=1)
    ap.add_argument("--slow", type=int, default=5, help="list the N slowest cases")
    ap.add_argument("-v", action="store_true", help="show output of failures")
    a = ap.parse_args()

    root = os.path.abspath(a.root)
    workroot = os.path.join(root, "tmp", "awkconf")
    cases = load_cases()
    if a.only:
        cases = [c for c in cases if re.search(a.only, c.id)]
    known, skip = load_known()

    if a.update:
        if not a.ref:
            sys.exit("--update needs --ref (the onetrue-awk binary)")
        for c in cases:
            if c.suite in HANDWRITTEN:
                continue
            out, st, _ = run_ref(c, a.ref, workroot, a.timeout)
            o, s = expected_paths(c)
            os.makedirs(os.path.dirname(o), exist_ok=True)
            with open(o, "wb") as f:
                f.write(out)
            with open(s, "w") as f:
                f.write(st + "\n")
        print("wrote expected/ for %d cases from %s" % (len(cases), a.ref))
        return 0

    emu = a.emu or os.path.join(root, "emu", "Linux", "o.emu")
    if not os.access(emu, os.X_OK):
        print("SKIP: no emulator at %s" % emu)
        return 77
    if not os.path.exists(os.path.join(root, "dis", "awk.dis")):
        print("SKIP: dis/awk.dis not built")
        return 77

    todo = [c for c in cases if c.id not in skip]

    def one(c):
        if a.ref and c.suite not in HANDWRITTEN:
            want = run_ref(c, a.ref, workroot, a.timeout)[:2]
        else:
            want = load_expected(c)
        got = run_emu(c, emu, root, workroot, a.timeout, a.jit)
        return c, want, got

    counts = {"PASS": 0, "FAIL": 0, "XFAIL": 0, "XPASS": 0, "NOREF": 0}
    bad = []
    times = []
    t0 = time.time()
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
        results = list(ex.map(one, todo))
    for c, want, got in results:
        gout, gst, gerr, el = got
        times.append((el, c.id))
        if want is None:
            counts["NOREF"] += 1
            print("NOREF  %s (no expected output: run --update)" % c.id)
            bad.append(c.id)
            continue
        ok = (gout, gst) == want
        listed = c.id in known
        if ok and not listed:
            counts["PASS"] += 1
            continue
        if ok and listed:
            counts["XPASS"] += 1
            print("XPASS  %s (passes now: take it out of known-failures)" % c.id)
            bad.append(c.id)
            continue
        if listed:
            counts["XFAIL"] += 1
            if a.v:
                print("XFAIL  %s: %s" % (c.id, known[c.id]))
            continue
        counts["FAIL"] += 1
        bad.append(c.id)
        print("FAIL   %s" % c.id)
        why = []
        if gst != want[1]:
            why.append("status %s, want %s" % (gst, want[1]))
        if gout != want[0]:
            why.append("output differs")
        print("       " + "; ".join(why))
        if a.v or len(bad) <= 20:
            print("       --- got\n" + "".join("       |" + l + "\n" for l in short(gout).splitlines()))
            print("       --- want\n" + "".join("       |" + l + "\n" for l in short(want[0]).splitlines()))
            if gerr.strip():
                print("       --- stderr\n       |" + short(gerr, 300).strip())
    print()
    for el, cid in sorted(times, reverse=True)[:a.slow]:
        print("slow   %6.2fs %s" % (el, cid))
    print("awk conformance: %d run, %d skipped; %s in %.0fs" % (
        len(todo), len(cases) - len(todo),
        ", ".join("%d %s" % (v, k) for k, v in counts.items() if v), time.time() - t0))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
