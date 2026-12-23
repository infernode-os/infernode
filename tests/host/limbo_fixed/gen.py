#!/usr/bin/env python3
# tests/host/limbo_fixed/gen.py SEED > fixed.b
#
# A Limbo program for limbo_fixed_test.sh: fixed point types of many
# scales, each operation made with operands given by their raw values
# (the integer the type holds), and every operand and result printed
# raw, one line each:  op scale-index [scale-index-2] x y result
# check.py then holds each to the exact answer.
import random, sys

SCALES = ["0.01", "0.003", "0.1", "1.0/3.0", "2.0**-8", "0.125", "0.7",
          "1e-5", "3.0", "10.0", "0.05", "5.0", "100.0", "1e-3", "0.5",
          "2.0", "2.0**-24", "7.0", "0.2", "1e-9"]

def main():
    rnd = random.Random(int(sys.argv[1]) if len(sys.argv) > 1 else 1)
    out = []
    w = out.append
    w("implement Fixedtest;")
    w('include "sys.m";\n\tsys: Sys;\ninclude "draw.m";')
    w("Fixedtest: module { init: fn(nil: ref Draw->Context, nil: list of string); };")
    for i, s in enumerate(SCALES):
        w(f"T{i}: type fixed({s});")
    w("init(nil: ref Draw->Context, nil: list of string)\n{\n\tsys = load Sys Sys->PATH;")
    for i, s in enumerate(SCALES):
        w(f"\tt{i}();")
    w("}")
    for i, s in enumerate(SCALES):
        sc = f"({s})"
        w(f"t{i}()\n{{")
        w(f"\ts := {sc};")
        w(f"\tx, y, z: T{i};")
        for _ in range(60):
            lim = rnd.choice([10, 1000, 1 << 15, 1 << 20, (1 << 31) - 1])
            x = rnd.randint(-lim, lim)
            y = rnd.randint(-lim, lim)
            if rnd.random() < 0.3 and y:
                x = y * rnd.randint(-40, 40)
            w(f"\tx = T{i}(real {x} * s); y = T{i}(real {y} * s);")
            w(f"\t{{ z = x * y; sys->print(\"mul {i} %d %d %d\\n\", int (real x / s), int (real y / s), int (real z / s)); }} exception {{ * => ; }}")
            if y:
                w(f"\t{{ z = x / y; sys->print(\"div {i} %d %d %d\\n\", int (real x / s), int (real y / s), int (real z / s)); }} exception {{ * => ; }}")
        for j, s2 in enumerate(SCALES):
            if j == i:
                continue
            for _ in range(4):
                lim = rnd.choice([10, 1000, 1 << 15, 1 << 20, (1 << 31) - 1])
                x = rnd.randint(-lim, lim)
                w(f"\tx = T{i}(real {x} * s);")
                w(f"\t{{ u := T{j}(x); sys->print(\"cvt {i} {j} %d %d\\n\", int (real x / s), int (real u / ({s2}))); }} exception {{ * => ; }}")
        w("}")
    print("\n".join(out))

if __name__ == "__main__":
    main()
