#!/usr/bin/env python3
#
# mountflags.py -- every copy of the mount flags in the tree (MREPL,
# MBEFORE, MAFTER, MCREATE, MREADONLY, MCACHE and their masks MORDER
# and MMASK), checked against module/sys.m.
#
#   tools/mountflags.py --check     exit 1 if a rule below is broken
#   tools/mountflags.py --list      each copy and its values
#
# Limbo passes Sys->MREPL ... Sys->MCACHE to bind and mount as numbers,
# and the C underneath reads them by its own header's names: each
# platform's include/lib9.h for the emulators, os/port/lib.h for the
# native kernels, include/kern.h for the host's tools. There are some
# two dozen copies and no compiler sees two of them together. A bind's
# flags are refused unless they are within MMASK, so a copy whose MMASK
# leaves a flag out refuses every bind that has it. That happened:
# os/port/lib.h had MMASK 0x17, without MREADONLY (0x8), so the native
# kernel refused every read-only bind, which agent confinement
# (appl/veltro/nsconstruct.b) is made of, while every emulator took
# them. The rules:
#
#   1. a header that defines any of the flags defines all six, and
#      MORDER and MMASK;
#   2. each has the value module/sys.m gives it;
#   3. MORDER is MBEFORE|MAFTER and MMASK the OR of all six;
#   4. a header of Limbo's constants for C (#define Sys_MREPL ...,
#      libinterp's) agrees with module/sys.m too.
#
# Headers are found by what they define, not by a list: any .h under
# the root (skipping .git, work trees and build output).
#
import os, re, sys

ROOT = os.environ.get("ROOT") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

FLAGS = ["MREPL", "MBEFORE", "MAFTER", "MCREATE", "MREADONLY", "MCACHE"]
MASKS = ["MORDER", "MMASK"]
SKIP = {".git", ".worktrees", "tmp", "node_modules"}

DEFRE = re.compile(r'^[ \t]*#[ \t]*define[ \t]+(Sys_)?(%s)[ \t]+(\S+)' % "|".join(FLAGS + MASKS), re.M)
CONRE = re.compile(r'^[ \t]*(%s)[ \t]*:[ \t]*con[ \t]+(\w+)[ \t]*;' % "|".join(FLAGS), re.M)

def lineof(src, pos):
    return src.count("\n", 0, pos) + 1

def num(s):
    try:
        return int(s.rstrip("uUlL"), 0)
    except ValueError:
        return None

def sysm():
    """{flag: value} from module/sys.m."""
    src = open(os.path.join(ROOT, "module", "sys.m"), errors="replace").read()
    return {m.group(1): num(m.group(2)) for m in CONRE.finditer(src)}

def headers():
    """[(file, {name: (value text, line)}, {Sys_ name: (value text, line)})]"""
    out = []
    for d, subs, files in os.walk(ROOT):
        subs[:] = sorted(s for s in subs if s not in SKIP)
        for f in sorted(files):
            if not f.endswith(".h"):
                continue
            p = os.path.join(d, f)
            try:
                src = open(p, errors="replace").read()
            except OSError:
                continue
            c, lim = {}, {}
            for m in DEFRE.finditer(src):
                (lim if m.group(1) else c)[m.group(2)] = (m.group(3), lineof(src, m.start()))
            if c or lim:
                out.append((os.path.relpath(p, ROOT), c, lim))
    return out

def main():
    want = sysm()
    bad = []
    for n in FLAGS:
        if want.get(n) is None:
            bad.append("module/sys.m: no value for %s" % n)
    if bad:
        for line in bad:
            print("FAIL: " + line)
        return 1
    want["MORDER"] = want["MBEFORE"] | want["MAFTER"]
    want["MMASK"] = 0
    for n in FLAGS:
        want["MMASK"] |= want[n]
    hs = headers()
    if "--list" in sys.argv:
        for f, c, lim in hs:
            d = c or lim
            print("%-36s %s" % (f, " ".join("%s=%s" % (n, d[n][0]) for n in FLAGS + MASKS if n in d)))
        return 0
    ncopies = 0
    for f, c, lim in hs:
        if c:
            ncopies += 1
            first = min(l for _, l in c.values())
            for n in FLAGS + MASKS:
                if n not in c:
                    why = ""
                    if n in FLAGS and "MMASK" in c:
                        v = num(c["MMASK"][0])
                        if v is not None and v & want[n] == want[n] and want[n] != 0:
                            why = " (its MMASK, line %d, lets 0x%x by all the same)" % (c["MMASK"][1], want[n])
                        elif want[n] != 0:
                            why = " (and its MMASK, line %d, refuses a bind with it)" % c["MMASK"][1]
                    bad.append("%s:%d: defines %s and not %s%s" % (f, first, " ".join(x for x in FLAGS + MASKS if x in c), n, why))
                    continue
                txt, line = c[n]
                v = num(txt)
                if v is None:
                    bad.append("%s:%d: %s is %s, not a number this can read" % (f, line, n, txt))
                elif v != want[n]:
                    if n == "MMASK":
                        out = [x for x in FLAGS if want[x] & ~v]
                        extra = v & ~want[n]
                        what = []
                        if out:
                            what.append("leaves out " + ", ".join("%s (0x%x)" % (x, want[x]) for x in out))
                        if extra:
                            what.append("has 0x%x that is no flag" % extra)
                        bad.append("%s:%d: MMASK is 0x%x, not 0x%x: it %s" % (f, line, v, want[n], " and ".join(what)))
                    elif n == "MORDER":
                        bad.append("%s:%d: MORDER is 0x%x, not MBEFORE|MAFTER (0x%x)" % (f, line, v, want[n]))
                    else:
                        bad.append("%s:%d: %s is 0x%x, and module/sys.m's Sys->%s is 0x%x" % (f, line, n, v, n, want[n]))
        for n, (txt, line) in sorted(lim.items(), key=lambda x: x[1][1]):
            v = num(txt)
            if n in FLAGS and v != want[n]:
                bad.append("%s:%d: Sys_%s is %s, and module/sys.m's Sys->%s is %d" % (f, line, n, txt, n, want[n]))
    if ncopies == 0:
        bad.append("no header under %s defines the mount flags" % ROOT)
    for line in bad:
        print("FAIL: " + line)
    if not bad:
        print("PASS: %d copies of the mount flags agree with module/sys.m, MMASK 0x%x in each" % (ncopies, want["MMASK"]))
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
