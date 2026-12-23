#!/usr/bin/env python3
# tests/host/limbo_fixed/check.py OUTPUT
#
# Holds the results gen.py's program printed to the exact answers. A
# result must be the exact product, quotient or conversion truncated
# toward zero (the VM's rule: libinterp/xec.c), except where the exact
# value lies within 2^-28 of an integer relative to its size: there the
# 31-bit constant the compiler makes for the scale cannot tell, and
# one off is allowed.  Prints a count and the first failures; exits 1
# on any.
import sys
from fractions import Fraction as F
sys.path.insert(0, __import__("os").path.dirname(__file__))
from gen import SCALES

def scale(s):
    return F(eval(s, {"__builtins__": {}}))

def trunc(q):
    t = abs(q.numerator) // q.denominator
    return t if q >= 0 else -t

def main():
    sc = [scale(s) for s in SCALES]
    n = bad = near = 0
    shown = []
    for line in open(sys.argv[1]):
        f = line.split()
        if not f or f[0] not in ("mul", "div", "cvt"):
            continue
        if f[0] == "cvt":
            i, j, x, r = int(f[1]), int(f[2]), int(f[3]), int(f[4])
            q = F(x) * sc[i] / sc[j]
        else:
            i, x, y, r = int(f[1]), int(f[2]), int(f[3]), int(f[4])
            q = F(x) * F(y) * sc[i] if f[0] == "mul" else F(x) / (F(y) * sc[i])
        want = trunc(q)
        if not -(1 << 31) <= want < 1 << 31:
            continue        # the result does not fit: its value is not the test's
        n += 1
        if r == want:
            continue
        fr = abs(q) - abs(want)
        d = min(fr, 1 - fr)
        if abs(r - want) == 1 and q != 0 and d <= abs(q) / (1 << 28):
            near += 1
            continue
        bad += 1
        if len(shown) < 8:
            shown.append(f"  {line.strip()}: exact {float(q)!r}, want {want}")
    print(f"{n} results, {near} one off where the exact value is within 2^-28 of an integer, {bad} wrong")
    for s in shown:
        print(s)
    sys.exit(1 if bad or n == 0 else 0)

if __name__ == "__main__":
    main()
