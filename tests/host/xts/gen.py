# Regenerates tests/host/xts/vectors.txt: XTS-AES-256 known answers.
# One case per line:
#   xts KEY UNIT PT CT      (hex; UNIT the data unit's number, decimal)
# Each is made twice and must agree: by OpenSSL's XTS, through Python's
# cryptography package, and by ref(), written here from IEEE 1619 5.3
# with nothing of OpenSSL's but the AES block.  The first lines are the
# standard's own vectors 10 and 11 (IEEE Std 1619-2007 Annex B), the first
# 16 bytes of each ciphertext checked against the printed ones.
# Lengths cross every boundary libsec/aesxts.c has: one block, 4 (the
# C's batch), 8, 32 (its chunk), and a disk's 512, 4096 and 16384.
# Run: python3 -I tests/host/xts/gen.py > tests/host/xts/vectors.txt
import random
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
r = random.Random(1619)
rb = lambda n: bytes(r.getrandbits(8) for _ in range(n))

def ossl(key, unit, pt):
    e = Cipher(algorithms.AES(key), modes.XTS(unit.to_bytes(16, "little"))).encryptor()
    return e.update(pt) + e.finalize()

def ref(key, unit, pt):
    ecb = lambda k, b: Cipher(algorithms.AES(k), modes.ECB()).encryptor().update(b)
    t = int.from_bytes(ecb(key[32:], unit.to_bytes(16, "little")), "little")
    out = b""
    for i in range(0, len(pt), 16):
        tb = t.to_bytes(16, "little")
        x = bytes(a ^ b for a, b in zip(pt[i:i+16], tb))
        out += bytes(a ^ b for a, b in zip(ecb(key[:32], x), tb))
        t <<= 1
        if t >> 128:
            t = (t & ((1 << 128) - 1)) ^ 0x87
    return out

def case(key, unit, pt):
    ct = ossl(key, unit, pt)
    assert ct == ref(key, unit, pt), (unit, len(pt))
    print("xts", key.hex(), unit, pt.hex(), ct.hex())
    return ct

# IEEE 1619-2007 Annex B, vectors 10 and 11: the key is digits of e and pi
std = bytes.fromhex("2718281828459045235360287471352662497757247093699959574966967627"
                    "3141592653589793238462643383279502884197169399375105820974944592")
ramp = bytes(range(256)) * 2
c = case(std, 0xff, ramp)
assert c[:16].hex() == "1c3b3a102f770386e4836c99e370cf9b", c.hex()
c = case(std, 0xffff, ramp)
assert c[:16].hex() == "77a31251618a15e6b92d1d66dffe7b50", c.hex()

for n in [16, 32, 48, 64, 80, 112, 128, 144, 496, 512, 528, 1024, 1040, 4096, 16384]:
    for unit in [0, 1, r.getrandbits(32), r.getrandbits(64), 2**64 - 1]:
        case(rb(64), unit, rb(n))
# tweaks whose top bit is set are where the multiplication reduces: many blocks of each
for _ in range(20):
    case(rb(64), r.getrandbits(64), rb(16 * r.randrange(1, 140)))
