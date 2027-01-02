"""What tests/host/upgrade_test.sh asks of a user's home from outside.

  check.py keys FILE [REFUSED]   the keys in a secstore key file, a line each
  check.py had BEFORE AFTER      every key of BEFORE is in AFTER (or refused)
  check.py tree BEFORE AFTER OLDROOT NEWROOT   no file of BEFORE is lost or changed in AFTER
  check.py sgcm2 FILE            write a key file as 0.10 did (account at version 3)
"""
import hashlib, hmac, os, sys
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

PW, USER = b"upgradeTest-1", os.environ.get("UPUSER", "root").encode()
STORE = "usr/inferno/secstore/" + USER.decode()


def dec(path):
    b = open(path, "rb").read()
    if b[:6] != b"SGCM3\n":
        sys.exit("%s is not SGCM3 but %r" % (path, b[:6]))
    salt, nonce = b[6:22], b[22:34]
    root = hashlib.pbkdf2_hmac("sha384", PW, b"secstore filekey 6\0" + USER, 200000, 48)
    k = hmac.new(root, b"secstore file 3" + salt, hashlib.sha384).digest()[:32]
    return AESGCM(k).decrypt(nonce, b[34:], b[:22]).decode()


def words(s):
    # Inferno's quoting: '...' with '' a quote
    out, cur, q, i = [], None, False, 0
    while i < len(s):
        c = s[i]
        if q:
            if c == "'" and s[i+1:i+2] == "'":
                cur += "'"
                i += 1
            elif c == "'":
                q = False
            else:
                cur += c
        elif c == "'":
            q, cur = True, cur or ""
        elif c in " \t":
            if cur is not None:
                out.append(cur)
            cur = None
        else:
            cur = (cur or "") + c
        i += 1
    if cur is not None:
        out.append(cur)
    return out


def keys(path):
    # a key is its attributes, in whatever order they are written
    return {frozenset(words(l)[1:]) for l in dec(path).split("\n") if l}


def name(k):
    return " ".join(sorted(a for a in k if not a.startswith("!")))


def files(home):
    r = {}
    top = os.path.join(home, ".infernode")
    for d, _, fs in os.walk(top):
        for f in fs:
            p = os.path.join(d, f)
            r[os.path.relpath(p, top)] = open(p, "rb").read()
    return r


def had(before, after):
    b, a = (os.path.join(h, ".infernode", STORE) for h in (before, after))
    old, new = keys(b + "/factotum"), keys(a + "/factotum")
    if os.path.exists(a + "/factotum.refused"):
        new |= keys(a + "/factotum.refused")
    lost = old - new
    for k in lost:
        print("LOST KEY:", name(k))
    print("%d keys before, %d of them kept" % (len(old), len(old - lost)))
    return not lost


def tree(before, after, oldroot, newroot):
    # what may differ, and how: the rest is the user's and as it was
    b, a = files(before), files(after)
    bad = []
    for f, data in sorted(b.items()):
        if f == STORE + "/factotum":
            continue                    # had() reads it
        if f.startswith("usr/inferno/snapshots/") and f != "usr/inferno/snapshots/on":
            continue                    # snapshot(8)'s log and status
        if f.startswith("tmp/"):
            continue
        if f == "usr/inferno/audit/log":
            if not a.get(f, b"").startswith(data):
                bad.append(f + ": the old records are not at its start")
            continue
        if data and f in ("venti/data", "venti/index", "usr/inferno/audit/venti/data", "usr/inferno/audit/venti/index"):
            if a.get(f + ".sha1") != data:
                bad.append(f + ": not kept whole as .sha1")
            continue
        if f == "usr/inferno/lib/profile":
            if data not in [v for k, v in a.items() if k.startswith("usr/inferno/lib/profile.old.")]:
                bad.append(f + ": the edited copy is not kept")
            continue
        # an agent prompt nobody edited follows the one shipped
        ship = {"lib/veltro-agents/task.txt": "lib/veltro/agents/task.txt"}.get(f)
        if ship and [data, a.get(f)] == [open(os.path.join(r, ship), "rb").read() for r in (oldroot, newroot)]:
            continue
        if f not in a:
            bad.append(f + ": gone")
        elif a[f] != data:
            bad.append(f + ": changed")
    for x in bad:
        print("  " + x)
    print("%d files before, %d lost or changed" % (len(b), len(bad)))
    return not bad


def sgcm2(path):
    key = hmac.new(PW, b"secstore filekey seed:" + USER, hashlib.sha256).digest()
    for _ in range(1, 100000):
        key = hmac.new(PW, key, hashlib.sha256).digest()
    salt, nonce, magic = os.urandom(16), os.urandom(12), b"SGCM2\n"
    fk = hmac.new(key, b"secstore file" + salt, hashlib.sha256).digest()
    pt = b"key proto=pass service=from010 user=alice !password=cheshire\n"
    open(path, "wb").write(magic + salt + nonce + AESGCM(fk).encrypt(nonce, pt, magic + salt))
    return True


if __name__ == "__main__":
    op, args = sys.argv[1], sys.argv[2:]
    if op == "keys":
        for k in sorted(map(name, keys(args[0]))):
            print(k)
        sys.exit(0)
    sys.exit(0 if {"had": had, "tree": tree, "sgcm2": sgcm2}[op](*args) else 1)
