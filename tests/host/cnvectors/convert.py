#!/usr/bin/env python3
"""
tests/host/cnvectors/convert.py STANDARDS > cases

Reads the vectors of crypto-notes' standards note (STANDARDS is its
notes/000014-standards) that are for something libsec has, and writes
them as vectest.c reads them: a line a case,

	op arg ... => result ...

each a string of hex digits, - for none, and ! for a refusal.  The
note's files are in the forms its own checks read (numbers in decimal,
octets after an x, bits after a b, curves by their parameters); the
third parties' files it keeps are as they came.  Wycheproof's and
NIST's cases are there in part: the note took what its own texts need.

What is left out, and counted on standard error: an AEAD nonce that is
not twelve bytes (RFC 5116 fixes the length and the note's answer for
another is a refusal; libsec takes SP 800-38D's others on purpose, and
tests/host/gcm has OpenSSL's answers for them) or a tag that is not
sixteen; AES-CCM; points that are
compressed or not 65 bytes, and keys and signatures of other lengths
(libsec's functions take fixed arrays: the parsers are Limbo's); curves
libsec has not; Ed448, contexts and prehashing; lengths in bits that
are not whole bytes.
"""
import hashlib, os, re, sys

root = sys.argv[1]
P256 = 2**256 - 2**224 + 2**192 + 2**96 - 1
P384 = 2**384 - 2**128 - 2**96 + 2**32 - 1
out, left = [], {}


def skip(why):
    left[why] = left.get(why, 0) + 1


def hx(tok):
    """the note's octets (x...) as hex, - for none"""
    assert tok[0] == "x", tok
    return tok[1:].lower() or "-"


def emit(*words):
    out.append(" ".join(words))


def lines(path):
    p = os.path.join(root, path)
    if not os.path.exists(p):
        skip("no " + path)
        return
    for line in open(p, errors="replace"):
        if line.startswith("#") or "=>" not in line:
            continue
        a, b = line.split("=>")
        yield a.split(), b.split()


def aead(path):
    for a, r in lines(path):
        if a[0] == "aead-encrypt":	# RFC 5116's order: K N P A, and K N A C
            op, alg, key, nonce, text, aad = a
        else:
            op, alg, key, nonce, aad, text = a
        if alg not in ("1", "2"):
            skip("AES-CCM")
            continue
        if len(nonce) != 1 + 24:
            skip("an AEAD nonce not of 12 bytes")
            continue
        res = "!" if r == ["fail"] else hx(r[0])
        emit("gcm-enc" if op == "aead-encrypt" else "gcm-dec", hx(key), hx(nonce), hx(aad), hx(text), "=>", res)


def chacha(path):
    p = os.path.join(root, path)
    if not os.path.exists(p):
        skip("no " + path)
        return
    def val(s):
        s = s.strip()
        return s[1:-1].encode().hex() if s.startswith('"') else s.lower()
    for block in re.split(r"\n\s*\n", open(p).read()):
        f = {}
        for line in block.splitlines():
            m = re.match(r"(\w+)\s*=\s*(.*)", line)
            if m:
                f[m.group(1).upper()] = m.group(2)
        key = f.get("KEY")
        if key is None:
            continue
        nonce, pt, ad, ct, tag = (val(f.get(k, "")) for k in (("NONCE" if "NONCE" in f else "IV"), ("IN" if "IN" in f else "PLAINTEXT"), ("AD" if "AD" in f else "AAD"), ("CT" if "CT" in f else "CIPHERTEXT"), "TAG"))
        if len(nonce) != 24 or len(tag) != 32:
            skip("an AEAD nonce not of 12 bytes" if len(nonce) != 24 else "an AEAD tag not of 16 bytes")
            continue
        bad = "FAILS" in f or "RESULT" in f
        if not bad:
            emit("ccp-enc", val(key), nonce, ad or "-", pt or "-", "=>", ct + tag)
        emit("ccp-dec", val(key), nonce, ad or "-", ct + tag, "=>", "!" if bad else (pt or "-"))


def ed(path):
    for a, r in lines(path):
        op = a[0]
        if not op.startswith("Ed25519-"):
            skip("Ed448, contexts and prehashing")
            continue
        if op == "Ed25519-verify":
            if len(a) == 6:		# text.vec: flag context key message signature => 1 1
                if a[1] != "0" or a[2] != "x":
                    skip("Ed448, contexts and prehashing")
                    continue
                pk, msg, sig, res = a[3], a[4], a[5], "".join(r)
            else:
                pk, msg, sig, ctx = a[1:5]
                res = r[0].lstrip("b")
                if ctx != "x":
                    skip("Ed448, contexts and prehashing")
                    continue
            if len(pk) != 65 or len(sig) != 129:
                skip("a key or signature of another length")
                continue
            # two answers: the text's check and the one that multiplies by the cofactor
            emit("ed-verify", hx(pk), hx(msg), hx(sig), "=>", res)
        elif op == "Ed25519-sign":
            if r[-1] == "fail" or len(a[3 if len(a) == 5 else 1]) != 65 or (len(a) == 4 and a[3] != "x"):
                skip("a key or signature of another length, or a context")
                continue
            if len(a) == 5:		# text.vec: flag context seed message => signature
                if a[1] != "0" or a[2] != "x":
                    continue
                seed, msg, sig = a[3], a[4], r[0]
            else:
                seed, msg, ctx = a[1:4]
                sig = r[1]
                emit("ed-pub", hx(seed), "=>", hx(r[0]))
            emit("ed-sign", hx(seed), hx(msg), "=>", hx(sig))
        elif op == "Ed25519-public":
            emit("ed-pub", hx(a[1]), "=>", hx(r[0]))


def x25519(path):
    for a, r in lines(path):
        if a[0] in ("X25519", "X25519-shared"):
            emit("x25519", hx(a[1]), hx(a[2]), "=>", hx(r[0]))
        elif a[0] == "X25519-public":
            emit("x25519", hx(a[1]), "09" + "00" * 31, "=>", hx(r[0]))
        elif a[0] == "X25519-iterate":
            emit("x25519-iter", "%08x" % int(a[1]), hx(a[2]), "=>", hx(r[0]))


def curve(a):
    """the name and byte length of the curve whose parameters follow the flag, or None"""
    p = int(a[2])
    return ("256", 32) if p == P256 else ("384", 48) if p == P384 else None


def num(tok, n):
    return "%0*x" % (2 * n, int(tok))


HASH = {"160": hashlib.sha1, "224": hashlib.sha224, "256": hashlib.sha256, "384": hashlib.sha384, "512": hashlib.sha512}


def sec1(path):
    for a, r in lines(path):
        op = a[0]
        if op not in ("second.diffieHellman-octets", "second.verify", "second.validation"):
            continue
        c = curve(a)
        if c is None:
            skip("a curve libsec has not")
            continue
        name, n = c
        rest = a[9:]		# after flag p a b Gx Gy n h
        if op == "second.diffieHellman-octets":
            d, pub = rest
            if name != "256":
                skip("ECDH vectors for a curve but P-256")
                continue
            if len(pub) != 1 + 2 * 65 or not pub.startswith("x04"):
                skip("a point compressed or not of 65 bytes")
                continue
            emit("ecdh256", num(d, n), pub[3:], "=>", "!" if r[0] == "b0" else hx(r[0]))
        elif op == "second.verify":
            bits, qx, qy, msg, rr, ss = rest
            if bits not in HASH or int(rr) >> (8 * n) or int(ss) >> (8 * n):
                skip("a signature of another hash or length")
                continue
            h = HASH[bits](bytes.fromhex(msg[1:])).hexdigest()
            emit("ecdsa" + name + "-verify", num(qx, n), num(qy, n), h, num(rr, n), num(ss, n), "=>", "0" + r[0].lstrip("b"))
        else:
            qx, qy = rest
            if int(qx) >> (8 * n) or int(qy) >> (8 * n):
                emit("valid" + name, "ff" * n, "ff" * n, "=>", "00")	# no such coordinate: stands for it
                continue
            emit("valid" + name, num(qx, n), num(qy, n), "=>", "00" if r[0] == "b0" else "01")


def sha(path):
    names = {"SHA-256": "sha256", "SHA-384": "sha384", "SHA-512": "sha512", "SHA3-256": "sha3-256", "SHA3-512": "sha3-512", "SHAKE128": "shake128", "SHAKE256": "shake256"}
    for a, r in lines(path):
        if a[0] not in names:
            continue
        bits = int(a[2])
        if bits % 8:
            skip("a length in bits that is not whole bytes")
            continue
        msg = a[1][1:1 + bits // 4].lower() or "-"
        if a[0].startswith("SHAKE"):
            if len(a) != 4 or int(a[3]) % 8:
                skip("a length in bits that is not whole bytes")
                continue
            emit(names[a[0]], msg, "%08x" % (int(a[3]) // 8), "=>", hx(r[0]))
        else:
            emit(names[a[0]], msg, "=>", hx(r[0]))


def aes(path):
    for a, r in lines(path):
        m = re.fullmatch(r"(INV)?AES-(128|192|256)", a[0])
        if m:
            emit("aes-dec" if m.group(1) else "aes-enc", hx(a[1]), hx(a[2]), "=>", hx(r[0]))


def mlkem(path, name):
    p = os.path.join(root, path)
    if not os.path.exists(p):
        skip("no " + path)
        return
    for block in re.split(r"(?m)^count = ", open(p).read()):
        f = dict(re.findall(r"(\w+) = (\w+)", block))
        if "ss_n" not in f:
            continue
        emit(name, f["d"], f["z"], f["msg"], "=>", f["pk"], f["sk"], f["ct"], f["ss"])
        emit(name + "-dec", f["sk"], f["ct_n"], "=>", f["ss_n"])


for f in ("wycheproof", "acvp", "cavp"):
    aead("second/vectors/Rfc5116Second/%s.vec" % f)
chacha("vectors/Rfc8439/pyca/boringssl.txt")
chacha("vectors/Rfc8439/pyca/openssl.txt")
for f in ("wycheproof", "edges", "acvp", "rfc"):
    ed("second/vectors/Rfc8032Second/%s.vec" % f)
ed("vectors/Rfc8032/text.vec")
x25519("vectors/Rfc7748/text.vec")
x25519("vectors/Rfc7748/iterated.vec")
for f in ("wycheproof", "wycheproof-long", "acvp", "acvp-long"):
    sec1("second/vectors/Sec1Second/%s.vec" % f)
sha("vectors/Fips180/rfc6234.vec")
sha("vectors/Fips202/pycryptodome.vec")
aes("vectors/Fips197/openssl.vec")
mlkem("vectors/Fips203/kat/kat_MLKEM_1024.rsp", "mlkem1024")
mlkem("vectors/Fips203/kat/kat_MLKEM_768.rsp", "mlkem768")

sys.stdout.write("\n".join(out) + "\n")
for why, n in sorted(left.items()):
    sys.stderr.write("left out: %d, %s\n" % (n, why))
