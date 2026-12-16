#!/usr/bin/env python3
"""check.py dir mode - sat_test.sh's judge: each answer against
expected, each assignment against the clauses (evaluated here), each
proof's check, and each hand-made proof's verdict.  Prints PASS/FAIL."""
import os, sys

d, mode = sys.argv[1], sys.argv[2]
fail = 0
def say(ok, what):
    global fail
    print("%s: sat %s: %s" % ("PASS" if ok else "FAIL", mode, what))
    if not ok:
        fail = 1

def clauses(name):
    cl, cur = [], []
    for line in open(os.path.join(d, name + ".cnf")):
        t = line.split()
        if not t or t[0] in ("c", "p"):
            continue
        for x in map(int, t):
            if x == 0:
                cl.append(cur); cur = []
            else:
                cur.append(x)
    return cl

def read(p):
    try:
        return open(p).read()
    except OSError:
        return ""

bad = []
for line in open(os.path.join(d, "expected")):
    name, want = line.split()
    out = read(os.path.join(d, name + ".out" + mode))
    got = "sat" if "s SATISFIABLE" in out else "unsat" if "s UNSATISFIABLE" in out else "none"
    if got != want:
        bad.append("%s: %s, want %s" % (name, got, want)); continue
    if got == "sat":
        vals = [int(x) for l in out.splitlines() if l.startswith("v ") for x in l.split()[1:]]
        asg = {abs(x): x > 0 for x in vals if x}
        if vals[-1:] != [0] or not all(any(asg.get(abs(l)) == (l > 0) for l in c) for c in clauses(name)):
            bad.append("%s: the assignment leaves a clause false" % name)
    else:
        if "s VERIFIED" not in read(os.path.join(d, name + ".chk" + mode)):
            bad.append("%s: its proof is not verified" % name)
n = sum(1 for _ in open(os.path.join(d, "expected")))
say(not bad, "%d problems answered as every assignment tried here says, each assignment satisfying its clauses, each proof verified by drat" % n + ("".join("\n\t" + b for b in bad)))

for line in open(os.path.join(d, "proofs")):
    name, want = line.split()
    out = read(os.path.join(d, name + ".hchk" + mode))
    got = "verified" if "s VERIFIED" in out else "refused" if "s NOT VERIFIED" in out else "none"
    say(got == want, "the hand-made proof %s is %s (%s)" % (name, want, got))
err = read(os.path.join(d, "h_neither.herr" + mode))
say("h_neither.drat:1:" in err and "neither RUP nor RAT" in err, "a refused proof names its line: " + err.strip())
sys.exit(fail)
