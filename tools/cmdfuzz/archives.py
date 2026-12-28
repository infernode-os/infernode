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
	if r.random() < .2 and b:
		b = b[:r.randrange(len(b))]
	op = r.choice(["x", "x", "ox", "t", "tv", "p", "d", "m", "r"])
	arg = " a" if op in ("d", "m", "r") else ""
	return Case("cd out; ar %s ../in%s" % (op, arg), {"in": b, "out/": None, "out/a": b"mine\n", "canary": b"keep\n"}, check=canary)


def evilname(r):
	return r.choice(["../canary", "../new", "/canary", "a/../../canary", "./../canary", "..", "out/../../new", "a/..", "/../new",
		"#/x", "#U/x", "//../canary", "x/", "/", ".", "a//b", "a/./b", "~/x", "..\\canary"])


class Iso:
	"""a CD image of a tree (names of path elements -> bytes, or a dict):
	plain, or with Rock Ridge, Joliet or Plan 9's extensions"""

	def __init__(self, r, tree, ext):
		self.r, self.ext, self.sec = r, ext, {}
		self.next = 20
		self.dirs = []		# where directories are, for damage
		if ext == "joliet":
			self.root = self.dir({}, "plain")
			j = self.dir(tree, "joliet")
		else:
			self.root = self.dir(tree, ext)
		self.sec[16] = self.desc(1, b"PLAN 9" if ext == "plan9" else b"", self.root)
		end = 17
		if ext == "joliet":
			self.sec[17] = self.desc(2, b"", j)
			end = 18
		self.sec[end] = (b"\xffCD001\1").ljust(2048, b"\0")

	def put(self, b):
		n = max(1, (len(b) + 2047) // 2048)
		a = self.next
		self.next += n
		self.sec[a] = b.ljust(n * 2048, b"\0")
		return a

	@staticmethod
	def both(n):
		return n.to_bytes(4, "little") + n.to_bytes(4, "big")

	def rec(self, name, addr, size, isdir, sysuse=b""):
		b = bytes([0, 0]) + self.both(addr) + self.both(size) + bytes([100, 2, 3, 4, 5, 6, 0, 2 * isdir, 0, 0, 1, 0, 0, 1, len(name)]) + name
		b += b"\0" * (len(b) & 1) + sysuse
		b += b"\0" * (len(b) & 1)
		return bytes([len(b)]) + b[1:]

	def desc(self, t, sysid, root):
		b = bytearray(2048)
		b[0:7] = bytes([t]) + b"CD001\1"
		b[8:40] = sysid.ljust(32)
		if t == 2:
			b[88:91] = b"%/@"
		b[128:132] = b"\0\x08\x08\0"
		b[156:190] = self.rec(b"\0", root[0], root[1], 1)
		return bytes(b)

	def dir(self, tree, ext, parent=None):
		sub = []
		me = self.next		# the directory is before what is in it: its size first
		recs = []
		at = {}

		def lay(recs):
			b = b""
			for x in recs:
				if len(b) % 2048 + len(x) > 2048:
					b += b"\0" * (-len(b) % 2048)
				b += x
			return b
		for i, (n, v) in enumerate(sorted(tree.items())):
			su, dn = b"", n.upper().encode() + b";1" * (not isinstance(v, dict))
			if ext == "joliet":
				dn = n.encode("utf-16-be") + ";1".encode("utf-16-be") * (not isinstance(v, dict))
			elif ext == "rock":
				dn = b"F%d.;1" % i
				mode = 0o40755 if isinstance(v, dict) else 0o100644
				su = b"PX\x24\1" + self.both(mode) + self.both(1) + self.both(0) + self.both(0)
				nm = n.encode()
				k = self.r.randint(1, 60)
				if len(nm) > 100 or self.r.random() < .2:	# the rest of the name is elsewhere
					c = b""
					rest = [nm[j:j + 200] for j in range(k, len(nm), 200)]
					for j, x in enumerate(rest):
						c += b"NM" + bytes([5 + len(x), 1, j < len(rest) - 1]) + x
					su += b"NM" + bytes([5 + len(nm[:k]), 1, bool(rest)]) + nm[:k]
					if rest:
						off = self.r.choice([0, 100])
						at[n] = (off, c)
						su += b"CE\x1c\1" + b"\0" * 24
				else:
					su += b"NM" + bytes([5 + len(nm), 1, 0]) + nm
			elif ext == "plan9":
				nm = n.encode()
				dn = b"F%d" % i
				head = 33 + len(dn)
				x = bytes([len(nm)]) + nm + b"\3sys\3sys"
				x += b"\0" * (len(x) & 1)
				su = x + ((0x80000000 | 0o755) if isinstance(v, dict) else 0o644).to_bytes(4, "little")
			recs.append([n, v, dn, su])
		dots = [self.rec(b"\0", me, 0, 1, b"SP\7\1\xbe\xef\0" + b"RR\5\1\0" if ext == "rock" else b""), self.rec(b"\1", me, 0, 1)]
		size = len(lay(dots + [self.rec(x[2], 0, 0, 0, x[3]) for x in recs]))
		size = (size + 2047) // 2048 * 2048
		self.next += size // 2048
		up = parent or (me, size)
		out = [self.rec(b"\0", me, size, 1, b"SP\7\1\xbe\xef\0" + b"RR\5\1\0" if ext == "rock" else b""), self.rec(b"\1", up[0], up[1], 1)]
		for n, v, dn, su in recs:
			if n in at:
				off, c = at[n]
				a = self.put(b"\0" * off + c)
				self.dirs.append(a)
				su = su[:-24] + self.both(a) + self.both(off) + self.both(len(c))
			if isinstance(v, dict):
				a, l = self.dir(v, ext, (me, size))
			else:
				a, l = self.put(v), len(v)
			out.append(self.rec(dn, a, l, isinstance(v, dict), su))
		self.sec[me] = lay(out).ljust(size, b"\0")
		self.dirs.append(me)
		return me, size

	def image(self):
		b = bytearray(self.next * 2048)
		for a, x in self.sec.items():
			b[a * 2048:a * 2048 + len(x)] = x
		return b


def isotree(r, ext, depth=0):
	t = {}
	for _ in range(r.choice([0, 1, 2, 3, 5, 5, 150, 400][:8 if depth == 0 else 6])):
		if ext == "plain":
			n = "".join(r.choice("abcxyz0189_") for _ in range(r.randint(1, 8)))
			if r.random() < .5:
				n += "." + r.choice(["c", "txt", "b"])
		else:
			n = "".join(r.choice("abcXYZ019._- é世") for _ in range(r.choice([1, 2, 5, 9, 20, 60])))
			if ext != "plan9" and len(n.encode()) > 128:
				n = n[:40]
			if ext == "rock" and r.random() < .1:
				n += "n" * r.randint(1, 120)
			if n in (".", "..") or ";" in n:
				continue
		if len(t) < 6 and depth < 4 and r.random() < .3:
			t[n] = isotree(r, ext, depth + 1)
		else:
			t[n] = data(r) if len(t) < 6 else b"%d" % len(t)
	return t


@kind
def iso(r):
	"""a CD image through 9660srv(4): every name and byte, whatever says what
	the names are"""
	ext = r.choice(["plain", "rock", "rock", "joliet", "plan9"])
	t = isotree(r, ext)
	want = {}

	def flat(t, p):
		for n, v in t.items():
			if isinstance(v, dict):
				flat(v, p + n + "/")
			else:
				want[p + n] = v
	flat(t, "")

	def check(res):
		got = {n[4:]: v for n, v in res.files.items() if n.startswith("out/") and v is not None}
		got.pop("", None)
		if got != want:
			miss = sorted(set(want) - set(got))
			more = sorted(set(got) - set(want))
			return "%s: %d of %d files; missing %r, not there %r, wrong %r" % (ext, len(got), len(want), miss[:3], more[:3], [n for n in want if n in got and got[n] != want[n]][:3])
	return Case("mkdir m; 9660srv in m; fs write out m; unmount m", {"in": bytes(Iso(r, t, ext).image()), "out/": None}, check=check)


@kind
def isobad(r):
	"""a damaged CD image: 9660srv says what is wrong and goes on serving"""
	ext = r.choice(["plain", "rock", "rock", "rock", "joliet", "plan9"])
	i = Iso(r, isotree(r, ext), ext)
	b = i.image()
	for _ in range(r.choice([1, 1, 2, 5, 20])):
		if r.random() < .15:
			at = 16 * 2048 + r.choice([0, 1, 8, 88, 128, 129, 156, 158, 161, 166, 169, 188]) + 2048 * r.randrange(2)
		else:
			at = r.choice(i.dirs) * 2048 + int(r.random() ** 3 * 2048)
			if r.random() < .6:		# a field's length, or the start of one
				for m in r.sample([b"PX", b"NM", b"CE", b"SP", b"RR", b";1"], 6):
					k = b.find(m, at, at + 600)
					if k >= 0:
						at = k + r.choice([0, 1, 2, 2, 2, 3, 4, 5, 12, 20])
						break
		b[at] = r.choice([0, 0, 1, 2, 4, 5, 33, 34, 47, 127, 128, 255, r.randrange(256)])
	if r.random() < .15:
		b = b[:r.randrange(len(b))]
	return Case("load std; mkdir m; if {9660srv in m} {du -a m > /dev/null; fs write out m; if {ls -d m} {unmount m}}", {"in": bytes(b), "out/": None, "canary": b"keep\n"}, check=canary)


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


def pkgtree(r, old=None):
	"""a tree to be made a package: names -> bytes, old changed if there is one"""
	t = {}
	for n, v in (old or {}).items():
		k = r.random()
		if k < .5:
			t[n] = v
		elif k < .8:
			t[n] = data(r, 200)
	for _ in range(r.choice([0, 1, 2, 4, 30])):
		n = "/".join(r.choice(["", "", "", " ", "'", "-"]) + word(r, r.choice([1, 2, 8]), .1, 0) for _ in range(r.randint(1, 3)))
		if n != "wrap" and not n.startswith("wrap/") and not any(o == n or o.startswith(n + "/") or n.startswith(o + "/") for o in [*t, *(old or {})]):
			t[n] = data(r, 200)
	return t


def nocr(b):
	return b.replace(b"\r\n", b"\n")


@kind
def install(r):
	"""a package and an update to it made by install/create, and installed by
	install/inst where nothing has been changed (ref) and where some has (out):
	what a person changed is kept, and install/wdiff says what differs"""
	v1 = pkgtree(r)
	v2 = pkgtree(r, v1)
	mine, sh = {}, []
	for n in list(v1) + [n for n in v2 if n not in v1]:
		k = r.random()
		if k < .15:
			mine[n] = r.choice([b"mine\n", b"", v2.get(n, b"x"), v1.get(n, b"y").replace(b"\n", b"\r\n")])
		elif k < .25 and n in v1:
			mine[n] = None
	files = {"out/": None, "ref/": None, "proto": b"+\n", "v1/": None, "v2/": None}
	for t, d in (v1, "v1/"), (v2, "v2/"):
		files.update({d + n: b for n, b in t.items()})
	for i, (n, b) in enumerate(mine.items()):
		if b is None:
			sh.append("rm " + q("out/" + n))
		else:
			files["m%d" % i] = b
			sh.append("mkdir -p %s; cp m%d %s" % (q(os.path.dirname("out/" + n)), i, q("out/" + n)))
	gz = r.random() < .2
	cat, p = ("| gzip ", ".gz") if gz else ("", "")
	line = "; ".join(["install/create -o -t 1000 -p proto -s v1 P %s> p1" % cat,
		"install/inst -r ref p1; install/inst -r out p1"] + sh + [
		"install/create -u -o -t 2000 -r ref -p proto -s v2 P %s> p2" % cat,
		"install/inst -r ref p2; install/inst -r out p2; install/wdiff -l -r ref P; echo END; install/wdiff -l -r out P"])
	want = {n: b for n, b in dict(v1, **mine).items() if b is not None}
	for n, b in v1.items():		# gone from the new one
		if n not in v2 and n in want and b in (want[n], nocr(want[n])):
			del want[n]
	for n, b in v2.items():
		if v1.get(n) == b:
			continue
		old = want.get(n)
		if old is None or n in v1 and v1[n] in (old, nocr(old)):
			want[n] = b
	differ = []
	for n in set(v1) | set(v2):
		b = v2.get(n, v1.get(n))
		if n in want and want[n] != b:
			differ.append("/%s modified" % n)
		elif n in v2 and n not in want:
			differ.append("/%s removed" % n)

	def got(res, d):
		return {n[4:]: v for n, v in res.files.items() if n.startswith(d) and v is not None and not n.startswith(d + "wrap/")}

	def check(res):
		for d, w in ("ref/", v2), ("out/", want):
			g = got(res, d)
			if g != w:
				return "%s: missing %r, not wanted %r, wrong %r" % (d, sorted(set(w) - set(g))[:3], sorted(set(g) - set(w))[:3], [n for n in w if n in g and g[n] != w[n]][:3])
		o = res.out.decode().split("END\n")
		if len(o) != 2 or o[0] != "" or sorted(o[1].split("\n")[:-1]) != sorted(differ):
			return "wdiff said %r, want %r" % (o, sorted(differ))
	return Case(line, files, ok=True, check=check)


@kind
def installbad(r):
	"""a package from a stranger: inst says what is wrong, ends, and writes and
	removes nothing outside the root it is given"""
	def pkg(t):
		w = "/wrap/P/%d" % t
		names = [r.choice(["/a", "/a/b", "/b", "/", "a", "/x y", "/wrap/P/9/package"] + ["/" + evilname(r)] * 3) for _ in range(r.randint(0, 4))]
		fs = [("/wrap", None), ("/wrap/P", None), (w, None), (w + "/" + r.choice(["package", "update", "other"]), r.choice([b"", b"%22d\n" % 1000, b"x"])),
			(w + "/md5sum", r.choice([b"", b"\n", b"x", b"".join(q(n).encode() + b" " + b"0" * 32 + b"\n" for n in sorted(names)), data(r, 200)]))]
		if r.random() < .6:
			fs.append((w + "/remove", "".join(n + "\n" for n in names + ["/../canary", "../canary", "/canary/../../canary", ""]).encode()))
		if r.random() < .4:
			fs.append((w + "/desc", r.choice([b"", b"\n", b"d", data(r, 100)])))
		fs += [(n, r.choice([None, data(r, 100)])) for n in names]
		b = b""
		for n, d in fs:
			c = d or b""
			size = str(len(c)) if r.random() < .97 else r.choice(["-1", "-90", "x", "", "4294967296", "9223372036854775807", "5"])
			b += ("%s %s u g %s %s\n" % (q(n), "20000000775" if d is None else "644", t, size)).encode() + c
		b += b"end of archive\n" * (r.random() < .9)
		return mutate(r, b) if r.random() < .3 else b
	f = r.choice(["", "", "-F ", "-c ", "-h ", "-u ", "-cF "])
	line = "; ".join(["install/inst %s-r out in" % f, "install/inst %s-r out p2%s" % (f, r.choice(["", " /a"])), "install/info in", "install/info -r out P", "install/wdiff -r out P", "install/wdiff -l -r out in"])

	def check(res):
		if res.files.pop("p2", None) != p2:
			return "a file outside its directory was changed"
		return canary(res)
	p2 = pkg(2000)
	return Case(line, {"in": pkg(1000), "p2": p2, "out/": None, "canary": b"keep\n"}, check=check)


@kind
def bundle(r):
	"""a tree through fs(1)'s bundle and unbundle"""
	t = {"t/" + n: v for n, v in tree(r).items()}

	def check(res):
		got = {n[4:]: v for n, v in res.files.items() if n.startswith("out/") and n != "out/"}
		want = {n[2:]: v for n, v in t.items()}
		if got != want:
			return "gave %r, want %r" % ({n: v and len(v) for n, v in got.items()}, {n: v and len(v) for n, v in want.items()})
	how = r.choice(["fs bundle t > in; fs write out {unbundle in}", "fs bundle t | fs write out {unbundle -}", "fs bundle t | cat > in; cat in | fs write out {unbundle -}"])
	return Case("mkdir -p t; " + how, dict(t, **{"out/": None}), check=check)


@kind
def bundlebad(r):
	"""bundles from a stranger: unbundle says what is wrong, ends, and
	writes nowhere else"""
	b = b"out 20000000755 u g 1 0\n"
	for _ in range(r.randint(1, 6)):
		if r.random() < .15:
			b += b"\n"
			continue
		n = r.choice(["a", "b", "x y", "", ".", "n" * 300] + [evilname(r)] * 2)
		isdir = r.random() < .3
		d = b"" if isdir else data(r)
		f = [q(n) or "''", "20000000755" if isdir else r.choice(["644", "644", "777", "-1", "zz", "77777777777"]), "u", "g", r.choice(["1", "-5", "x"]),
			r.choice([str(len(d))] * 6 + ["-1", "-60", "99999999", "4294967296", "9223372036854775807", "x"])]
		if r.random() < .05:
			f.pop(r.randrange(6))
		b += " ".join(f).encode() + b"\n" + d
	b += b"end of archive\n" * (r.random() < .8)
	if r.random() < .2:
		b = mutate(r, b)
	typed = "load alphabet; typeset /fs; type /string /fd /fs/fs /status; import /fs/unbundle /fs/write /read; autoconvert string fd /read; -{unbundle in | write out}"
	how = r.choice([typed, "fs write out {unbundle in}", "fs write out {unbundle -} < in", "fs print {unbundle in}", "fs size {unbundle in}", "fs bundle {unbundle in}"])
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
	if r.random() < .2 and b:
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
