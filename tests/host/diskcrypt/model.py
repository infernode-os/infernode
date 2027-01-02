#!/usr/bin/env python3
# An encrypted volume (diskcrypt(2)) read and made by Python from the
# manual's description alone, with OpenSSL's XTS, HKDF, HMAC and
# AES-GCM (the cryptography package): tests/host/diskcrypt_test.sh.
#
#   model.py read IMG RECOVERYFILE OFF LEN    the data's bytes, in clear
#   model.py make IMG SIZE                    a volume; its recovery key printed
#   model.py slots IMG                        the names of its slots
import hashlib, hmac, os, sys, time
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives import hashes

HDR, UNIT, SALT = 65536, 4096, b"infernode diskcrypt 1"
hkdf = lambda salt, ikm, info, n: HKDF(algorithm=hashes.SHA384(), length=n, salt=salt, info=info).derive(ikm)

def header(f, off):
    f.seek(off)
    b = f.read(HDR)
    text = b.rstrip(b"\0")
    assert b[len(text):] == bytes(HDR - len(text)) and text.endswith(b"\n"), "not a header"
    lines = text.decode().split("\n")[:-1]
    w = lines[0].split(" ")
    assert w[0] == "diskcrypt" and w[1] == "1" and len(w) == 8, lines[0]
    assert lines[-1].startswith("check "), "no check"
    return dict(id=w[2], gen=int(w[3]), unit=int(w[4]), dataoff=int(w[5]), datalen=int(w[6]), backup=int(w[7]),
        slots=lines[1:-1], check=lines[-1][6:], body=text[:text.rindex(b"check ")])

def rectext(key):
    t = (key + hashlib.sha384(key).digest()[:2]).hex()
    return "-".join(t[i:i+4] for i in range(0, len(t), 4))

def reckey(text):
    b = bytes.fromhex("".join(c for c in text if c in "0123456789abcdef"))
    assert len(b) == 34 and hashlib.sha384(b[:32]).digest()[:2] == b[32:], "not a recovery key"
    return b[:32]

def openslot(h, key):
    for line in h["slots"]:
        head, wrapped = line.rsplit(" ", 1)
        f = head.split(" ")
        if f[2] != "recovery":
            continue
        kn = hkdf(bytes.fromhex(f[8]), key, b"infernode slot 1", 44)
        try:
            return AESGCM(kn[:32]).decrypt(kn[32:], bytes.fromhex(wrapped), (h["id"] + "\n" + head).encode())
        except Exception:
            pass
    sys.exit("the recovery key opens no slot")

def check(h, secret):
    return hmac.new(hkdf(SALT, secret, b"check", 48), h["body"], hashlib.sha384).hexdigest()

def xts(h, secret, unit, data, enc):
    key = hkdf(SALT, secret, ("xts 1 " + h["id"]).encode(), 32) + hkdf(SALT, secret, ("xts 2 " + h["id"]).encode(), 32)
    c = Cipher(algorithms.AES(key), modes.XTS(unit.to_bytes(16, "little")))
    c = c.encryptor() if enc else c.decryptor()
    return c.update(data) + c.finalize()

if sys.argv[1] == "slots":
    with open(sys.argv[2], "rb") as f:
        print(" ".join(l.split(" ")[1] for l in header(f, 0)["slots"]))
elif sys.argv[1] == "read":
    img, rec, off, n = sys.argv[2], open(sys.argv[3]).read(), int(sys.argv[4]), int(sys.argv[5])
    with open(img, "rb") as f:
        h = header(f, 0)
        assert header(f, h["backup"]) == h, "the copies differ"
        size = os.fstat(f.fileno()).st_size
        assert h["unit"] == UNIT and h["dataoff"] == 1 << 20 and h["backup"] == (size // HDR - 1) * HDR
        assert h["datalen"] == (h["backup"] - h["dataoff"]) // UNIT * UNIT
        secret = openslot(h, reckey(rec))
        assert check(h, secret) == h["check"], "the header's check is not the description's"
        first, last = off // UNIT, (off + n - 1) // UNIT
        f.seek(h["dataoff"] + first * UNIT)
        out = b"".join(xts(h, secret, u, f.read(UNIT), 0) for u in range(first, last + 1))
        sys.stdout.buffer.write(out[off - first * UNIT:][:n])
elif sys.argv[1] == "make":
    img, size = sys.argv[2], int(sys.argv[3])
    secret, key, part = os.urandom(32), os.urandom(32), os.urandom(32)
    backup = (size // HDR - 1) * HDR
    h = dict(id=os.urandom(8).hex(), dataoff=1 << 20, backup=backup)
    h["datalen"] = (backup - h["dataoff"]) // UNIT * UNIT
    body = "diskcrypt 1 %s 1 %d %d %d %d\n" % (h["id"], UNIT, h["dataoff"], h["datalen"], backup)
    for name in ("python1", "python2"):
        head = "slot %s recovery %d nopin - - - %s" % (name, int(time.time()), part.hex())
        kn = hkdf(part, key, b"infernode slot 1", 44)
        body += head + " " + AESGCM(kn[:32]).encrypt(kn[32:], secret, (h["id"] + "\n" + head).encode()).hex() + "\n"
    h["body"] = body.encode()
    hdr = (body + "check " + check(h, secret) + "\n").encode().ljust(HDR, b"\0")
    with open(img, "wb") as f:
        f.truncate(size)
        f.write(hdr)
        for u in range(0, 16):
            f.seek(h["dataoff"] + u * UNIT)
            f.write(xts(h, secret, u, (b"unit %d of a volume Python made " % u).ljust(UNIT, b"."), 1))
        f.seek(backup)
        f.write(hdr)
    print(rectext(key))
