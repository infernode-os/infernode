# Adds to tests/host/ecc/vectors.txt the cases a signature made by a
# library never is, which ecc.c's checks are for (mutation testing, with
# crypto-notes' tools/mutate, found each check could be taken out and
# the test still pass).  The arithmetic is this file's own, affine and
# slow.  A signature needs no private key: for any point Q and numbers
# u1, u2, R = u1*G + u2*Q gives r = R.x mod n, s = r/u2, e = u1*s; and
# for any point R, numbers s and e, Q = (s*R - e*G)/r.
#
#   ver     BITS x y hash r s want   verification of (r, s) by (x, y) is want (0 or 1)
#   badecdh BITS d x y               ECDH with the point (x, y) is refused
#
# Run: python3 -I tests/host/ecc/gen.py > tests/host/ecc/vectors.txt
#      python3 -I tests/host/ecc/edges.py >> tests/host/ecc/vectors.txt
import random

rnd = random.Random("ecc edges")		# the same cases each time
CURVES = {
    256: (2**256 - 2**224 + 2**192 + 2**96 - 1,
          0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B,
          0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
          0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5,
          0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551),
    384: (2**384 - 2**128 - 2**96 + 2**32 - 1,
          0xB3312FA7E23EE7E4988E056BE3F82D19181D9C6EFE8141120314088F5013875AC656398D8A2ED19D2A85C8EDD3EC2AEF,
          0xAA87CA22BE8B05378EB1C71EF320AD746E1D3B628BA79B9859F741E082542A385502F25DBF55296C3A545E3872760AB7,
          0x3617DE4A96262C6F5D9E98BF9292DC29F8F41DBD289A147CE9DA3113B5F0B8C00A60B1CE1D7E819D7A431D7C90EA0E5F,
          0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973),
}


def add(P, Q, p):
    if P is None: return Q
    if Q is None: return P
    if P[0] == Q[0]:
        if (P[1] + Q[1]) % p == 0: return None
        l = (3 * P[0] * P[0] - 3) * pow(2 * P[1], -1, p) % p
    else:
        l = (Q[1] - P[1]) * pow(Q[0] - P[0], -1, p) % p
    x = (l * l - P[0] - Q[0]) % p
    return x, (l * (P[0] - x) - P[1]) % p


def mul(k, P, p):
    R = None
    while k:
        if k & 1: R = add(R, P, p)
        P = add(P, P, p)
        k >>= 1
    return R


def lift(x, p, b):
    """a point with this x, or None; p is 3 mod 4"""
    y2 = (x * x * x - 3 * x + b) % p
    y = pow(y2, (p + 1) // 4, p)
    return (x, y) if y * y % p == y2 else None


def point_from(x, p, b):
    while True:
        P = lift(x, p, b)
        if P: return P
        x += 1


for bits, (p, b, gx, gy, n) in CURVES.items():
    nb = bits // 8
    G = (gx, gy)
    h = lambda v: format(v, "0%dx" % (2 * nb))
    def ver(Q, e, r, s, want):
        print("ver", bits, h(Q[0]), h(Q[1]), h(e), h(r), h(s), want)
    def any_sig(Q):
        while True:
            u1, u2 = rnd.randrange(1, n), rnd.randrange(1, n)
            R = add(mul(u1, G, p), mul(u2, Q, p), p)
            r = R[0] % n
            if r:
                s = r * pow(u2, -1, n) % n
                return u1 * s % n, r, s
    def key_for(R, r, s, e):
        """the key under which (r, s) signs e with R as the nonce's point"""
        T = add(mul(s, R, p), mul((n - e) % n, G, p), p)
        return mul(pow(r, -1, n), T, p)

    # a public key whose x is small: it verifies; with p added to x it is no point's encoding
    Q = point_from(rnd.randrange(1, 2**64), p, b)
    e, r, s = any_sig(Q)
    ver(Q, e, r, s, 1)
    ver((Q[0] + p, Q[1]), e, r, s, 0)
    print("badecdh", bits, h(rnd.randrange(1, n)), h(Q[0] + p), h(Q[1]))
    # a point not of the curve, to verify by
    ver((Q[0], (Q[1] + 1) % p), e, r, s, 0)
    # the key at 0, 0
    ver((0, 0), e, r, s, 0)

    # r small: n + r still fits, is the same number mod n, and is refused; so with s
    R = point_from(rnd.randrange(1, 2**64), p, b)
    r, e = R[0], rnd.randrange(1, n)
    s = rnd.randrange(1, 2**64)
    Q = key_for(R, r, s, e)
    ver(Q, e, r, s, 1)
    ver(Q, e, r + n, s, 0)
    ver(Q, e, r, s + n, 0)
    ver(Q, e, 0, s, 0)
    ver(Q, e, r, 0, 0)
    ver(Q, e, n, s, 0)
    ver(Q, e, r, n, 0)

    # R's x between n and p: r is x - n
    R = point_from(n + rnd.randrange(1, 2**64), p, b)
    assert n <= R[0] < p
    r, e, s = R[0] - n, rnd.randrange(1, n), rnd.randrange(1, n)
    Q = key_for(R, r, s, e)
    ver(Q, e, r, s, 1)

    # u1*G + u2*Q the point at infinity: Q = -(e/r)*G, whatever r and s are
    e, r, s = rnd.randrange(1, n), rnd.randrange(1, n), rnd.randrange(1, n)
    Q = mul((n - e) * pow(r, -1, n) % n, G, p)
    assert add(mul(e * pow(s, -1, n) % n, G, p), mul(r * pow(s, -1, n) % n, Q, p), p) is None
    ver(Q, e, r, s, 0)

    # a hash that is not below n: all ones, of the curve's length and longer (its leftmost bytes are taken)
    Q = mul(rnd.randrange(1, n), G, p)
    for hl in (nb, 64):
        ee = (2**(8 * nb) - 1) % n
        while True:
            k = rnd.randrange(1, n)
            R = mul(k, G, p)
            r = R[0] % n
            if r: break
        s = rnd.randrange(1, n)
        Qh = key_for(R, r, s, ee)
        print("ver", bits, h(Qh[0]), h(Qh[1]), "ff" * hl, h(r), h(s), 1)
