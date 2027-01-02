#!/usr/bin/env python3
# The known answers of tests/keyslot_test.b: slots made from the
# description in keyslot(2), with Python's hashlib and cryptography.  The
# device is tests/fakekey.b with the secret "kat".
#
# model.py key DIR makes an ML-KEM-1024 key, DIR/seed and DIR/pk, and
# model.py open DIR opens DIR/out, which keyslot(2) sealed to it.
import hashlib, hmac, sys
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes

if len(sys.argv) == 3:
    from cryptography.hazmat.primitives.asymmetric.mlkem import MLKEM1024PrivateKey as K
    d = sys.argv[2]
    if sys.argv[1] == "key":
        k = K.generate()
        open(d + "/seed", "wb").write(k.private_bytes_raw())
        open(d + "/pk", "wb").write(k.public_key().public_bytes_raw())
        sys.exit(0)
    k = K.from_seed_bytes(open(d + "/seed", "rb").read())
    c = open(d + "/out", "rb").read()
    kn = HKDF(algorithm=hashes.SHA384(), length=44, salt=b"infernode seal 1", info=b"key").derive(k.decapsulate(c[:1568]))
    p = AESGCM(kn[:32]).decrypt(kn[32:], c[1568:], b"a test\n" + c[:1568])
    sys.exit(p != b"sealed for Python")

vol = "0123456789abcdef"
secret = bytes(range(32))

def slot(head, part, ikm):
    kn = HKDF(algorithm=hashes.SHA384(), length=44, salt=part, info=b"infernode slot 1").derive(ikm)
    w = AESGCM(kn[:32]).encrypt(kn[32:], secret, (vol + "\n" + head).encode())
    return head + " " + w.hex()

key = bytes(range(100, 132)); part = bytes(range(200, 232))
print(slot("slot 'my safe' recovery 1800000000 nopin - - - " + part.hex(), part, key))
t = (key + hashlib.sha384(key).digest()[:2]).hex()
print("-".join(t[i:i+4] for i in range(0, len(t), 4)))

mac = lambda s: hmac.new(b"kat", s.encode(), hashlib.sha256).hexdigest()
cred = mac("credential 0")[:32]; salt = bytes(range(50, 82)); part = bytes(range(150, 182))
print(slot("slot yubi device 4000000000 nopin /tmp/katkey %s %s %s" % (cred, salt.hex(), part.hex()),
    part, bytes.fromhex(mac(cred + " " + salt.hex()))))

pw = "correct horse 電池"
salt = bytes(range(10, 42)); part = bytes(range(60, 92))
ikm = hashlib.pbkdf2_hmac("sha384", pw.encode(), b"keyslot password 1\0" + salt, 200000, 48)
print(slot("slot login password 1900000000 nopin - 200000 %s %s" % (salt.hex(), part.hex()), part, ikm))
