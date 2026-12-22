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


def evilname(r):
	return r.choice(["../canary", "../new", "/canary", "a/../../canary", "./../canary", "..", "out/../../new", "a/..", "/../new",
		"#/x", "#U/x", "//../canary", "x/", "/", ".", "a//b", "a/./b", "~/x", "..\\canary"])


UNARCH = "archfs -m m in; for i in `{du -na m | sed 's/ [0-9]*$//;s/^m\\///'} {if {ftest -f m/^$i} {mkdir -p out/^`{basename -d $i}; cp m/^$i out/^$i}}; unmount m"


@kind
def mkfs(r):
	"""a tree archived by disk/mkfs, and unpacked by disk/mkext or served by
	archfs(4)"""
	t = {"t/" + n: v for n, v in tree(r).items()}

	def check(res):
		got = {n[4:]: v for n, v in res.files.items() if n.startswith("out/") and n != "out/"}
		want = {n[2:]: v for n, v in t.items()}
		if got != want:
			return "gave %r, want %r" % ({n: v and len(v) for n, v in got.items()}, {n: v and len(v) for n, v in want.items()})
	how = r.choice(["disk/mkext -d out < in", "load std; mkdir m; " + UNARCH])
	return Case("mkdir -p t; echo + > proto; disk/mkfs -a -s t proto > in; " + how, dict(t, **{"out/": None}), check=check)


@kind
def mkfsbad(r):
	"""mkfs archives from a stranger: archfs and mkext say what is wrong, end,
	and write nowhere else"""
	b = b""
	for _ in range(r.randint(1, 5)):
		n = r.choice(["/a", "/a/b", "/b", "/a/", "//a", "/", "", "a", "/a/./b", "/x y", "/" + "n" * 300] + ["/" + evilname(r)] * 4)
		d = data(r) if r.random() < .8 else b""
		f = [q(n) or "''", r.choice(["644", "644", "644", "20000000755", "777", "-1", "zz", "77777777777"]), "u", "g", r.choice(["1", "-5", "99999999999"]),
			r.choice([str(len(d))] * 5 + ["-1", "-60", "0", "99999999", "4294967296", "9223372036854775807", "9223372036854775808", "x", ""])]
		if r.random() < .05:
			f.pop(r.randrange(6))
		b += " ".join(f).encode() + b"\n" + d
	b += b"end of archive\n" * (r.random() < .8)
	if r.random() < .2:
		b = mutate(r, b)
	how = r.choice(["disk/mkext -d out < in", "disk/mkext -d out /a < in", "disk/mkext -h < in", "load std; mkdir out/m; archfs -m out/m in; du -a out/m; cat out/m/a out/m/b; unmount out/m"])
	return Case(how, {"in": b, "out/": None, "canary": b"keep\n"}, check=canary)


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
