#!/usr/bin/env python3
# The known answers of tests/keyslot_test.b: slots made from the
# description in keyslot(2), with Python's hashlib and cryptography.  The
# device is tests/fakekey.b with the secret "kat".
import hashlib, hmac
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes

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
