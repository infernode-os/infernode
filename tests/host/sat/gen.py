#!/usr/bin/env python3
"""gen.py dir - problems for sat_test.sh, with their answers worked out
here, by trying every assignment (none of sat(2)'s code is used).

Writes dir/NAME.cnf for each problem and dir/expected, a line each:
NAME sat|unsat.  Also the hand-made proofs the checker must accept or
refuse, as dir/NAME.drat with dir/proofs (NAME verified|refused)."""
import itertools, os, random, sys

d = sys.argv[1]
rng = random.Random(1)
expected = []

def write(name, nv, clauses):
    with open(os.path.join(d, name + ".cnf"), "w") as f:
        f.write("c %s\np cnf %d %d\n" % (name, nv, len(clauses)))
        for c in clauses:
            f.write(" ".join(map(str, c)) + " 0\n")

def brute(nv, clauses):
    for bits in itertools.product((False, True), repeat=nv):
        if all(any(bits[abs(l) - 1] == (l > 0) for l in c) for c in clauses):
            return True
    return False

# random 3-SAT near the threshold, both answers
for i in range(60):
    nv = rng.randint(6, 13)
    nc = int(nv * rng.uniform(3.8, 4.8))
    cl = []
    for _ in range(nc):
        vs = rng.sample(range(1, nv + 1), 3)
        cl.append([v if rng.random() < 0.5 else -v for v in vs])
    name = "r%02d" % i
    write(name, nv, cl)
    expected.append((name, "sat" if brute(nv, cl) else "unsat"))

# pigeons into holes: n+1 into n cannot be
def php(n):
    v = lambda p, h: p * n + h + 1
    cl = [[v(p, h) for h in range(n)] for p in range(n + 1)]
    for h in range(n):
        for p in range(n + 1):
            for q in range(p + 1, n + 1):
                cl.append([-v(p, h), -v(q, h)])
    return (n + 1) * n, cl
for n in (3, 4, 5):
    nv, cl = php(n)
    write("php%d" % n, nv, cl)
    expected.append(("php%d" % n, "unsat"))
# n into n can
nv, cl = php(4)
cl = [c for c in cl if not all(abs(l) > 4 * 4 for l in c) or len(c) == 2]
cl = [c for c in cl if not (len(c) == 4 and min(abs(l) for l in c) > 16)]
write("fit4", nv, cl)
expected.append(("fit4", "sat" if brute(nv, cl) else "unsat"))

# odd shapes: an empty clause, a tautology, a unit both ways, a variable
# no clause uses, a clause spread over lines
write("empty", 2, [[1, 2], []])
expected.append(("empty", "unsat"))
write("taut", 3, [[1, -1], [2, 3], [-2]])
expected.append(("taut", "sat"))
write("units", 1, [[1], [-1]])
expected.append(("units", "unsat"))
with open(os.path.join(d, "spread.cnf"), "w") as f:
    f.write("c spread\np cnf 4 2\n1\n-2 0 3\n4 0\n")
expected.append(("spread", "sat"))

with open(os.path.join(d, "expected"), "w") as f:
    for n, a in expected:
        f.write("%s %s\n" % (n, a))

# proofs by hand: (name, cnf, proof, verdict)
xor = [[1, 2], [-1, 2], [1, -2], [-1, -2]]
hand = [
    ("rup", xor, "1 0\n0\n", "verified"),
    ("rat", xor, "c a fresh variable: RAT, not RUP\n3 0\n1 0\n0\n", "verified"),
    ("deleted", xor, "d 1 -2 0\n1 0\n0\n", "refused"),
    ("neither", [[1, 2], [-1, 2]], "-2 0\n0\n", "refused"),
    ("noempty", xor, "1 0\n", "verified"),
    ("short", xor, "c no step: the clauses alone propagate nothing\n", "refused"),
    ("cutshort", xor, "3 0\n", "refused"),
    ("bogus", [[1, 2]], "0\n", "refused"),
    ("multi", xor, "1\n0\n0\n", "verified"),
]
with open(os.path.join(d, "proofs"), "w") as f:
    for name, cl, proof, verdict in hand:
        write("h_" + name, 3, cl)
        with open(os.path.join(d, "h_" + name + ".drat"), "w") as g:
            g.write(proof)
        f.write("h_%s %s\n" % (name, verdict))
