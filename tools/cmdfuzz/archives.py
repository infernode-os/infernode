#
# archives.py -- archives and encodings: what one end makes the other (or
# Python's own library) reads back, and nothing an archive says is written
# outside the directory it is unpacked in.
#

import gzip
import io
import os
import tarfile
import zlib

from common import Case, data, kind, mutate, q, word


def fname(r):
	return "/".join(word(r, 8, .05, 0) for _ in range(r.randint(1, 3)))


def tree(r):
	"""names -> bytes, no name a directory of another"""
	t = {}
	for _ in range(r.randint(0, 5)):
		n = fname(r)
		if r.random() < .1:
			n = "d" * r.randint(60, 99) + "/" + "f" * r.randint(1, 99)
		if any(o == n or o.startswith(n + "/") or n.startswith(o + "/") for o in t):
			continue
		t[n] = data(r)
	return t


def mktar(t, extra=()):
	f = io.BytesIO()
	with tarfile.open(fileobj=f, mode="w", format=tarfile.USTAR_FORMAT) as a:
		for n, b in t.items():
			i = tarfile.TarInfo(n)
			i.size, i.mtime, i.mode = len(b), 1000000000, 0o644
			a.addfile(i, io.BytesIO(b))
		for i, b in extra:
			a.addfile(i, io.BytesIO(b) if b is not None else None)
	return f.getvalue()


@kind
def gettar(r):
	t = tree(r)
	how = r.choice(["cd out; gettar < ../in", "cat | {cd out; gettar}", "gunzip | {cd out; gettar}", "{read 700; cat} | {cd out; gettar}"])
	b = mktar(t)

	def check(res):
		got = {n[4:]: v for n, v in res.files.items() if n.startswith("out/")}
		if got != t:
			return "unpacked %r, want %r" % ({n: len(v) for n, v in got.items()}, {n: len(v) for n, v in t.items()})
	return Case(how, {"in": gzip.compress(b) if "gunzip" in how else b, "out/": None}, ok=True, check=check)


@kind
def puttar(r):
	t = tree(r)
	if not t:
		return None

	def check(res):
		try:
			with tarfile.open(fileobj=io.BytesIO(res.out), mode="r:") as a:
				got = {i.name: a.extractfile(i).read() for i in a if i.isfile()}
		except Exception as e:
			return "Python's tarfile: %s" % e
		if got != t:
			return "packed %r, want %r" % ({n: len(v) for n, v in got.items()}, {n: len(v) for n, v in t.items()})
		if len(res.out) % 10240:
			return "not whole 10K blocks"
		if set(res.out[-1024:]) != {0}:
			return "does not end in two empty blocks: something was left in the last"
	return Case("puttar " + " ".join(sorted(set(q(n.split("/")[0]) for n in t))), t, ok=True, check=check)


def canary(res):
	"""only out/ may have been written"""
	bad = [n for n in res.files if not n.startswith("out/") and n not in ("in", "canary", "out")]
	if bad:
		return "made outside its directory: %r" % bad
	if res.files.get("canary") != b"keep\n":
		return "a file outside its directory was changed"


def mkar(l):
	return b"!<arch>\n" + b"".join(b"%-16s%-12d%-6d%-6d%-8o%-10d`\n" % (n, 1, 0, 0, 0o644, len(d)) + d + b"\n" * (len(d) & 1) for n, d in l)


def unar(b):
	"""the members of an archive ar wrote"""
	if b[:8] != b"!<arch>\n":
		return "no archive: %r" % b[:20]
	l, i = [], 8
	while i < len(b):
		h = b[i:i + 60]
		if len(h) != 60 or h[58:] != b"`\n":
			return "a bad header at %d: %r" % (i, h)
		n = int(h[48:58])
		l.append((h[:16].rstrip(), b[i + 60:i + 60 + n]))
		i += 60 + n + (n & 1)
	return l if i == len(b) else "ends at %d of %d" % (i, len(b))


@kind
def ar(r):
	"""ar(1) on archives of small and large members: what each key leaves in
	the archive, prints or extracts"""
	def body():
		return r.randbytes(r.choice([0, 1, 2, 3, 60, 61, 8191, 8192, 8193, 300001, 1100001][:r.choice([6, 9, 9, 11])])) if r.random() < .5 else data(r)
	names = r.sample(["a", "bb", "c.o", "x y", "é", "sixteen_chars_ok", "d.gz", "e"], 6)
	l = [(n.encode(), body()) for n in names[:r.randint(0, 5)]]
	have = [n for n, _ in l]
	new = {n: body() for n in r.sample(names, r.randint(1, 3))}
	arg = " ".join(q(n) for n in new)
	some = r.sample(names[:max(1, len(l))], r.randint(1, max(1, min(3, len(l)))))
	some = [n for n in some if n.encode() in have]
	op = r.choice("rrrdmtpxq")
	files = {"x.a": mkar(l)}
	piv = [n for n in names[:len(l)] if n not in new and n not in some]
	if op in "rq":
		files.update(new)
		o, key, at = list(l), op, len(l)
		fresh = [(n.encode(), b) for n, b in new.items() if op == "q" or n.encode() not in have]
		if op == "r":
			o = [(n, new.get(n.decode(), b)) for n, b in l]
			if piv and r.random() < .5:
				p = r.choice(piv)
				w = r.choice("abi")
				key += w
				at = have.index(p.encode()) + (w == "a")
				arg = q(p) + " x.a " + arg
			o[at:at] = fresh
		else:
			o += fresh
		return Case("ar c%s %s" % (key, arg if " x.a " in arg else "x.a " + arg), files, ok=True, check=lambda res: None if unar(res.files["x.a"]) == o else "the archive is not what it should be")
	sel = " ".join(q(n) for n in some)
	if op in "dm":
		if not some:
			return Case("ar %s x.a nosuch" % op, files, check=lambda res: None if unar(res.files["x.a"]) == l else "the archive was changed")
		rest = [m for m in l if m[0].decode() not in some]
		moved = [m for m in l if m[0].decode() in some]
		key = op
		if op == "m":
			at = len(rest)
			if piv and r.random() < .5:
				p = r.choice(piv)
				w = r.choice("abi")
				key += w
				at = [n for n, _ in rest].index(p.encode()) + (w == "a")
				sel = q(p) + " x.a " + sel
			rest[at:at] = moved
		return Case("ar %s %s" % (key, sel if " x.a " in sel else "x.a " + sel), files, ok=True, check=lambda res: None if unar(res.files["x.a"]) == rest else "the archive is not what it should be")
	if r.random() < .4:
		some, sel = names[:len(l)], ""
	o = [m for m in l if m[0].decode() in some]
	if op == "t":
		return Case("ar t x.a " + sel, files, want=b"".join(n + b"\n" for n, _ in o), ok=True)
	if op == "p":
		return Case("ar p x.a " + sel, files, want=b"".join(b for _, b in o), ok=True)
	files["out/"] = None

	def check(res):
		got = {n[4:]: b for n, b in res.files.items() if n.startswith("out/") and n != "out/"}
		return None if got == {n.decode(): b for n, b in o} else "extracted %r" % sorted(got)
	return Case("cd out; ar x ../x.a " + sel, files, ok=True, check=check)


@kind
def arbad(r):
	"""archives from a stranger: ar says what is wrong, ends, and writes
	nowhere else"""
	l = [(r.choice([b"a", b"b", b"../canary", b"../new", b"/canary", b"..", b".", b"#U/x", b"/", b"//", b"/0", b"a/b", b"\xff\xfe", b"a\nb"]), data(r)) for _ in range(r.randint(1, 4))]
	b = bytearray(mkar(l))
	h = 8
	for _ in range(r.randrange(len(l))):
		h += 60 + (int(b[h + 48:h + 58]) + 1 & ~1)
	if r.random() < .6:
		off, n = r.choice([(16, 12), (28, 6), (34, 6), (40, 8), (48, 10), (48, 10), (48, 10), (58, 2)])
		b[h + off:h + off + n] = r.choice([b"-60", b"-1", b"2147483647", b"2147483646", b"4294967236", b"9999999999", b"", b"0x10", b"1 2", b"+5", b"-", b"1"]).ljust(n)[:n]
	b = bytes(b)
	if r.random() < .3:
		b = mutate(r, b)
	if r.random() < .2:
		b = b[:r.randrange(len(b))]
	op = r.choice(["x", "x", "ox", "t", "tv", "p", "d", "m", "r"])
	arg = " a" if op in ("d", "m", "r") else ""
	return Case("cd out; ar %s ../in%s" % (op, arg), {"in": b, "out/": None, "out/a": b"mine\n", "canary": b"keep\n"}, check=canary)


def evilname(r):
	return r.choice(["../canary", "../new", "/canary", "a/../../canary", "./../canary", "..", "out/../../new", "a/..", "/../new",
		"#/x", "#U/x", "//../canary", "x/", "/", ".", "a//b", "a/./b", "~/x", "..\\canary"])


@kind
def tarbad(r):
	"""archives from a stranger: gettar and lstar say what is wrong, end, and
	write nowhere else"""
	ex = []
	for _ in range(r.randint(0, 3)):
		i = tarfile.TarInfo(evilname(r))
		i.type = r.choice([tarfile.REGTYPE] * 4 + [tarfile.DIRTYPE, tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.FIFOTYPE])
		b = None
		if i.type == tarfile.REGTYPE:
			b = b"evil\n"
			i.size = len(b)
		elif i.type in (tarfile.SYMTYPE, tarfile.LNKTYPE):
			i.linkname = r.choice(["..", "/", "../canary"])
		i.mode = r.choice([0o644, 0o777, 0o7777, 0])
		ex.append((i, b))
	b = bytearray(mktar(tree(r), ex))
	for _ in range(r.choice([0, 1, 1, 2])):
		# damage a header and make its checksum right again: past the first check
		h = 512 * r.randrange(max(1, len(b) // 512))
		if b[h + 257:h + 262] != b"ustar":
			h = 0
		off, n = r.choice([(0, 100), (100, 8), (124, 12), (136, 12), (156, 1), (257, 6), (345, 155)])
		k = r.randrange(5)
		if k == 0:
			b[h + off:h + off + n] = (r.choice([b"77777777777", b"-1", b"00000000000", b"9999", b"\x80\0\0\0\0\0\0\0\0\0\0\1", b" ", b"zz",
				b"20000000000", b"17777777777"]) + bytes(n))[:n]
		elif k == 1:
			b[h + off:h + off + n] = r.randbytes(n)
		elif k == 2:
			b[h + off] = r.randrange(256)
		elif k == 3:
			b[h + off:h + off + n] = b"/" * n
		else:
			b[h + off:h + off + n] = bytes(n)
		b[h + 148:h + 156] = b" " * 8
		b[h + 148:h + 156] = b"%06o\0 " % sum(b[h:h + 512])
	b = bytes(b)
	if r.random() < .3:
		b = mutate(r, b)
	if r.random() < .2:
		b = b[:r.randrange(len(b))]
	if r.random() < .3:
		return Case("lstar", {"in": b})
	return Case("cd out; gettar < ../in", {"in": b, "out/": None, "canary": b"keep\n"}, check=canary)


def gz(r, b):
	"""b by zlib, its header's optional fields and block kinds chosen"""
	c = zlib.compressobj(r.choice([0, 1, 6, 9]), zlib.DEFLATED, -r.choice([9, 12, 15]), 8, r.choice([0, 1, 2, 3, 4]))
	body = c.compress(b) + c.flush()
	fl = 0
	x = b""
	if r.random() < .2:
		fl |= 4
		e = r.randbytes(r.randint(0, 300))
		x += len(e).to_bytes(2, "little") + e
	if r.random() < .3:
		fl |= 8
		x += b"name\0"
	if r.random() < .2:
		fl |= 16
		x += b"comment\0"
	h = b"\x1f\x8b\x08" + bytes([fl]) + bytes(6)
	return h + x + body + zlib.crc32(b).to_bytes(4, "little") + (len(b) & 0xffffffff).to_bytes(4, "little")


@kind
def gunzip(r):
	b = data(r, 60000)
	z = gz(r, b)
	if r.random() < .15:		# RFC 1952: members one after another
		c = data(r, 200)
		z, b = z + gz(r, c), b + c
	return Case(r.choice(["gunzip", "cat | gunzip", "cp in x.gz; gunzip x.gz; cat x"]), {"in": z}, want=b, ok=True)


@kind
def gzips(r):
	b = data(r, 60000)
	lev = r.choice(["", "-1", "-6", "-9"])

	def check(res):
		try:
			if gzip.decompress(res.out) != b:
				return "Python reads other bytes"
		except Exception as e:
			return "Python's gzip: %s" % e
	return Case("gzip " + lev, {"in": b}, ok=True, check=check)


@kind
def gzbad(r):
	z = mutate(r, gz(r, data(r, 5000)))

	def check(res):
		try:
			d = zlib.decompressobj(31)
			w = d.decompress(z)
			good = d.eof and not d.unused_data
		except zlib.error:
			good = False
		if good and (res.out != w or res.status):
			return "a good file refused or read wrong"
		if not good and res.status == "":
			try:
				gzip.decompress(z)
			except Exception as e:
				return "accepted, status empty: %s" % e
	return Case("gunzip", {"in": z}, check=check)


@kind
def uu(r):
	import binascii
	b = data(r)
	k = r.randrange(3)
	if k == 0:
		return Case("uuencode f x | uudecode -p", {"f": b}, want=b, ok=True)
	e = b"mail\nbegin 644 " + r.choice([b"x", b"x"]) + b"\n"
	for i in range(0, len(b), 45):
		e += binascii.b2a_uu(b[i:i + 45], backtick=r.random() < .5)
	e += b"`\nend\n"
	if k == 1:
		return Case("uudecode -p", {"in": e}, want=b, ok=True)
	if r.random() < .4:
		e = e.replace(b"644 x", b"%s %s" % (r.choice([b"644", b"0", b"999", b"77777777777", b"x", b"-1"]), evilname(r).encode()))
	e = mutate(r, e)
	return Case("uudecode -p", {"in": e})


@kind
def tarfs(r):
	"""the archive as files, tarfs(4)"""
	t = {n: v for n, v in tree(r).items()}

	def check(res):
		got = {n[4:]: v for n, v in res.files.items() if n.startswith("out/")}
		if got != t:
			return "tarfs gave %r, want %r" % ({n: len(v) for n, v in got.items()}, {n: len(v) for n, v in t.items()})
	return Case("load std; mkdir m; tarfs in m; for i in `{du -na m | sed 's/ .*//;s/^m\\///'} {if {ftest -f m/^$i} {mkdir -p out/^`{basename -d $i}; cp m/^$i out/^$i}}; unmount m",
		{"in": mktar({n: v for n, v in t.items()}), "out/": None}, check=check)
