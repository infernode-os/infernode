#!/usr/bin/env python3
"""mkeccbase.py >eccbase.h: the multiples of the base points of P-256 and
P-384 that ecc.c's ptbasemul adds up, as constants.

A scalar is nd odd digits (ecc.c:/^recode), k = sum d[i] 16^i.  Table t (of nd/8)
holds d * 16^(8t) * G for d = 1, 3 .. 15, affine x then y, each in the Montgomery
domain (times 2^(64n) mod p) as n limbs, least significant first.
Nothing here is secret; tests/host/ecc_test.sh makes every entry again
with the general multiplication and compares."""

CURVES = {
    "p256": (4,
        0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff,
        0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296,
        0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5),
    "p384": (6,
        0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff,
        0xaa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7,
        0x3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f),
}

def add(p, P, Q):
    if P is None: return Q
    if Q is None: return P
    (x1, y1), (x2, y2) = P, Q
    if x1 == x2:
        if (y1 + y2) % p == 0: return None
        l = (3 * x1 * x1 - 3) * pow(2 * y1, -1, p) % p
    else:
        l = (y2 - y1) * pow(x2 - x1, -1, p) % p
    x3 = (l * l - x1 - x2) % p
    return x3, (l * (x1 - x3) - y1) % p

def limbs(v, n):
    return ", ".join("0x%016XULL" % (v >> 64 * i & 2**64 - 1) for i in range(n))

print("/* made by mkeccbase.py, which says what this is; do not edit */")
for name, (n, p, gx, gy) in CURVES.items():
    R, nd = 2 ** (64 * n), 16 * n
    print(f"\nstatic const limb {name}gtab[{nd // 8} * 8 * 2 * {n}] = {{")
    B = (gx, gy)
    for t in range(nd // 8):
        M = None
        for d in range(1, 16):
            M = add(p, M, B)
            if d % 2 == 0: continue
            print(f"\t/* {d} * 16^{8 * t} * G */")
            for c in M:
                for i in range(0, n, 2):
                    print("\t" + limbs(c * R % p >> 64 * i, 2) + ",")
        for _ in range(32):
            B = add(p, B, B)
    print("};")
