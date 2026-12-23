#!/usr/bin/env python3
# tests/host/limbo_parity/parity.py ROOT EMU LIMBO WORK [source.b ...]
# limbo_parity_test.sh's other half: see there.
import filecmp, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

ROOT, EMU, LIMBO, W = sys.argv[1:5]
os.chdir(ROOT)
jobs = int(os.environ.get("PARITY_JOBS") or min(os.cpu_count() or 1, 6))
limit = int(os.environ.get("TIMEOUT") or 900)

# What neither may take: i = p.next = q puts a ref in an int. The rule that
# a field through which a structure may reach itself is marked cyclic was
# dropped (2015) by leaving such a field "not an lval" with nothing said, and
# the checking of whatever the assignment was part of stopped there.
BAD = """implement Bad;
include "sys.m";
include "draw.m";
Bad: module { init: fn(nil: ref Draw->Context, nil: list of string); };
N: adt { v: int; next: ref N; kids: array of ref N; };
init(nil: ref Draw->Context, nil: list of string)
{
	p := ref N(1, nil, nil);
	q := ref N(2, nil, nil);
	p.kids = array[] of {q};
	%s
}
"""
bad = [("i: int; i = p.next = q;", False), ("s: string; s = p.next = q;", False),
       ("i: int; i = *p = *q;", False), ("r: ref N; r = p.next = q; *p = *q; if(r == nil) p = nil;", True)]
rc = 0

srcs = sys.argv[5:]
if not srcs:
    r = subprocess.run(["git", "ls-files", "*.b"], capture_output=True, text=True)
    srcs = [s for s in r.stdout.split("\n") if s and " " not in s and "'" not in s]
    if not srcs:        # no git: a release's tree
        srcs = [os.path.relpath(os.path.join(d, f), ROOT) for t in ("appl", "tests", "os")
                for d, _, fs in os.walk(t) for f in fs if f.endswith(".b")]

def native(a):
    i, s = a
    o = os.path.join(ROOT, W, "%d.c.dis" % i)
    try:
        subprocess.run([LIMBO, "-I" + ROOT + "/module", "-o", o, os.path.basename(s)],
                       cwd=os.path.dirname(s) or ".", capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        print("FAIL: the compiler in C hung on", s)
    return a if os.path.exists(o) else None

with ThreadPoolExecutor(jobs) as ex:
    todo = [a for a in ex.map(native, enumerate(srcs)) if a]

for k, (stmt, _) in enumerate(bad):
    with open(os.path.join(W, "bad%d.b" % k), "w") as f:
        f.write(BAD % stmt)
    subprocess.run([LIMBO, "-I" + ROOT + "/module", "-o", "bad%d.c.dis" % k, "bad%d.b" % k], cwd=W, capture_output=True)

def hosted(k):
    sh = os.path.join(W, "run%d.sh" % k)
    with open(sh, "w") as f:
        for i, s in todo[k::jobs]:
            f.write("cd /%s; limbo -I/module -o /%s/%d.l.dis %s >/%s/%d.err >[2=1]\n"
                    % (os.path.dirname(s), W, i, os.path.basename(s), W, i))
        if k == 0:
            for j in range(len(bad)):
                f.write("cd /%s; limbo -I/module -o bad%d.l.dis bad%d.b >/dev/null >[2=1]\n" % (W, j, j))
        f.write("echo halt > /dev/sysctl\n")
    try:
        subprocess.run([EMU, "-c1", "-pheap=1024m", "-pmain=512m", "-r" + ROOT, "/dis/sh.dis", "/" + sh],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=limit)
    except subprocess.TimeoutExpired:
        print("FAIL: an emulator did not finish in %d s" % limit)

with ThreadPoolExecutor(jobs) as ex:
    list(ex.map(hosted, range(jobs)))

for k, (stmt, good) in enumerate(bad):
    for x, who in (("c", "C"), ("l", "Limbo")):
        if os.path.exists(os.path.join(W, "bad%d.%s.dis" % (k, x))) != good:
            print("FAIL: the compiler in %s %s: %s" % (who, "refused" if good else "took", stmt))
            rc = 1
same, refused, differ = 0, [], []
for i, s in todo:
    c, l = (os.path.join(W, "%d.%s.dis" % (i, x)) for x in "cl")
    if not os.path.exists(l):
        try:
            why = open(os.path.join(W, "%d.err" % i), errors="replace").read().strip().split("\n")[0]
        except OSError:
            why = "not reached"
        refused.append((s, why))
    elif filecmp.cmp(c, l, shallow=False):
        same += 1
    else:
        differ.append(s)
for s, why in refused[:20]:
    print("FAIL: the compiler in Limbo made nothing of %s: %s" % (s, why[:200]))
for s in differ[:20]:
    print("FAIL: the two compilers give different modules for", s)
if not todo:
    print("FAIL: the compiler in C compiled nothing")
print("%s: %d sources, %d the same module from both compilers, %d refused, %d different"
      % ("PASS" if todo and same == len(todo) else "FAIL", len(todo), same, len(refused), len(differ)))
if rc == 0:
    print("PASS: both refuse an assignment to a field used as another type")
sys.exit(rc if todo and same == len(todo) else 1)
