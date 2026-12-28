#
# gitrepo.py -- git/fs, git/log and git/status on repositories made here, whole
# and damaged (gitpack), and random work with the git commands against a model
# of it, the objects they leave read back here (gitwork).  No git is needed on
# the host; with CMDFUZZ_GIT set, the host's "git fsck --strict" is asked too.
#

import hashlib
import os
import shutil
import struct
import subprocess
import tempfile
import zlib

import common
from common import Case, kind

TYPES = {"commit": 1, "tree": 2, "blob": 3, "tag": 4}


def oid(typ, body):
	return hashlib.sha1(b"%s %d\0" % (typ.encode(), len(body)) + body).digest()


def tkey(e):
	"""git's order of a tree: a directory as though its name ended with /"""
	return e[1] + (b"/" if e[0] == 0o40000 else b"")


def treebody(ents):
	return b"".join(b"%o %s\0" % (m, n) + h for m, n, h in sorted(ents, key=tkey))


class Store(dict):
	"""oid -> (type, body)"""

	def put(self, typ, body):
		h = oid(typ, body)
		self[h] = (typ, body)
		return h

	def tree(self, fs):
		"""fs: path -> (mode, bytes)"""
		sub, ents = {}, []
		for p, (m, b) in fs.items():
			d, s, rest = p.partition("/")
			if s:
				sub.setdefault(d, {})[rest] = (m, b)
			else:
				ents.append((m, d.encode(), self.put("blob", b)))
		for d, x in sub.items():
			ents.append((0o40000, d.encode(), self.tree(x)))
		return self.put("tree", treebody(ents))

	def commit(self, tree, parents, msg, when=1000000000):
		who = b"A U Thor <a@example.com> %d +0000" % when
		return self.put("commit", b"tree " + tree.hex().encode() + b"\n" +
			b"".join(b"parent " + p.hex().encode() + b"\n" for p in parents) +
			b"author " + who + b"\ncommitter " + who + b"\n\n" + msg)


def varint(n):
	o = b""
	while True:
		b = n & 0x7f
		n >>= 7
		o += bytes([b | (0x80 if n else 0)])
		if not n:
			return o


def mkdelta(base, new):
	"""new from base: what they share at each end copied, the rest given"""
	n = min(len(base), len(new))
	a = 0
	while a < n and base[a] == new[a]:
		a += 1
	z = 0
	while z < n - a and base[-1 - z] == new[-1 - z]:
		z += 1
	o = varint(len(base)) + varint(len(new))

	def copy(off, ln):
		r = b""
		while ln > 0:
			k = min(ln, 0x10000)
			c, args = 0x80, b""
			for i in range(4):
				b = off >> (8 * i) & 0xff
				if b:
					c |= 1 << i
					args += bytes([b])
			for i in range(2):
				b = k >> (8 * i) & 0xff
				if b:
					c |= 0x10 << i
					args += bytes([b])
			r += bytes([c]) + args
			off += k
			ln -= k
		return r
	o += copy(0, a)
	mid = new[a:len(new) - z]
	while mid:
		o += bytes([len(mid[:127])]) + mid[:127]
		mid = mid[127:]
	return o + copy(len(base) - z, z)


def objhdr(t, n):
	b = t << 4 | n & 15
	n >>= 4
	o = b""
	while n:
		o += bytes([b | 0x80])
		b = n & 0x7f
		n >>= 7
	return o + bytes([b])


def ofs(n):
	o = [n & 0x7f]
	n >>= 7
	while n:
		n -= 1
		o.insert(0, 0x80 | n & 0x7f)
		n >>= 7
	return bytes(o)


def mkpack(r, store, hs, large=False):
	"""(pack, idx) of the objects hs, some as deltas of others before them"""
	p = b"PACK" + struct.pack(">II", 2, len(hs))
	at, crc = {}, {}
	last = {}
	for h in hs:
		typ, body = store[h]
		off = len(p)
		base = last.get(typ)
		if base is not None and body and store[base][1] and r.random() < .6:	# git takes no delta under 4 bytes
			d = mkdelta(store[base][1], body)
			if r.random() < .6:
				e = objhdr(6, len(d)) + ofs(off - at[base]) + zlib.compress(d)
			else:
				e = objhdr(7, len(d)) + base + zlib.compress(d)
		else:
			e = objhdr(TYPES[typ], len(body)) + zlib.compress(body, r.choice([0, 1, 9]))
		at[h], crc[h] = off, zlib.crc32(e)
		if base is None or r.random() < .7:
			last[typ] = h
		p += e
	p += hashlib.sha1(p).digest()
	return p, mkidx(p, at, crc, large)


def mkidx(p, at, crc, large=False):
	hs = sorted(at)
	x = b"\377tOc" + struct.pack(">I", 2)
	x += b"".join(struct.pack(">I", sum(1 for h in hs if h[0] <= i)) for i in range(256))
	x += b"".join(hs) + b"".join(struct.pack(">I", crc[h]) for h in hs)
	big = b""
	for h in hs:
		if large and h != hs[0]:	# git takes no index with every offset large
			x += struct.pack(">I", 0x80000000 | len(big) // 8)
			big += struct.pack(">Q", at[h])
		else:
			x += struct.pack(">I", at[h])
	x += big + p[-20:]
	return x + hashlib.sha1(x).digest()


def loose(store, h):
	typ, body = store[h]
	return "objects/%s/%s" % (h.hex()[:2], h.hex()[2:]), zlib.compress(b"%s %d\0" % (typ.encode(), len(body)) + body)


NAMES = ["a", "b", "a.c", "a-b", "a0", "ab", "Z", "x y", "é", "d", "d.x", "lib", "lib-a", "'q'", "$h", "#n", "-n", "*"]
CONF = b"[core]\n\trepositoryformatversion = 0\n\tbare = false\n"


def content(r):
	k = r.random()
	if k < .08:
		return b""
	if k < .2:
		return bytes(r.randrange(256) for _ in range(r.choice([1, 20, 300])))
	b = "".join(common.line(r) + "\n" for _ in range(r.randint(1, 12))).encode()
	if k < .3:
		b *= r.choice([50, 700])
	return b


def newpath(r, fs):
	"""a path that no file of fs is a directory of, nor a directory in it"""
	while True:
		p = "/".join(r.choice(NAMES) for _ in range(r.choice([1, 1, 1, 2, 2, 3])))
		if any(q.startswith(p + "/") or p.startswith(q + "/") for q in fs):
			continue
		return p


def edit(r, fs):
	fs = dict(fs)
	for _ in range(r.randint(1, 4)):
		if fs and r.random() < .3:
			del fs[r.choice(sorted(fs))]
		elif fs and r.random() < .5:
			p = r.choice(sorted(fs))
			fs[p] = (fs[p][0], fs[p][1] + content(r))
		else:
			p = newpath(r, fs)
			fs[p] = (r.choice([0o100644, 0o100644, 0o100755]), content(r))
	return fs


def history(r, store, n):
	"""n commits one after another: [(oid, files)]"""
	out, fs, par = [], {}, []
	for i in range(n):
		fs = edit(r, fs)
		c = store.commit(store.tree(fs), par, b"commit %d\n\nmore\n" % i, 1000000000 + i)
		out.append((c, fs))
		par = [c]
	return out


def layout(r, store, refs, head):
	"""the files of a .git: objects loose and in packs, refs loose and packed"""
	hs = sorted(store)
	r.shuffle(hs)
	k = r.choice([0, len(hs), r.randint(0, len(hs))])
	f = {"HEAD": head, "config": CONF, "refs/heads": None, "refs/tags": None, "objects/pack": None}
	for h in hs[:k]:
		n, b = loose(store, h)
		f[n] = b
	rest = hs[k:]
	packs = []
	while rest:
		n = len(rest) if r.random() < .7 else r.randint(1, len(rest))
		p, x = mkpack(r, store, rest[:n], r.random() < .15)
		nm = "objects/pack/pack-" + p[-20:].hex()
		f[nm + ".pack"], f[nm + ".idx"] = p, x
		packs.append(nm)
		rest = rest[n:]
	pr = b""
	for n in sorted(refs):
		if r.random() < .5:
			pr += refs[n].hex().encode() + b" " + n.encode() + b"\n"
			if r.random() < .3:	# and an older one, packed: the loose one is what counts
				f[n] = refs[n].hex().encode() + b"\n"
		else:
			f[n] = refs[n].hex().encode() + b"\n"
	if pr:
		f["packed-refs"] = b"# pack-refs with: peeled fully-peeled sorted \n" + pr
	return f, packs


def q(s):
	return "'" + s.replace("'", "''") + "'"


def reads(store, hs):
	"""the line that reads each object through git/fs, and what it prints"""
	l, want = [], b""
	for h in hs:
		typ, body = store[h]
		o = "m/object/" + h.hex()
		if typ == "blob":
			l.append("cat " + o)
			want += body
		elif typ == "commit":
			l.append("cat %s/msg %s/parent %s/hash" % (o, o, o))
			hd, _, msg = body.partition(b"\n\n")
			want += msg + b"".join(x[7:] + b"\n" for x in hd.split(b"\n") if x.startswith(b"parent ")) + h.hex().encode() + b"\n"
	return l, want


def damage(r, b):
	b = bytearray(b)
	for _ in range(r.choice([1, 1, 2, 5])):
		k = r.random()
		if not b:
			break
		i = r.randrange(len(b)) if r.random() < .6 else r.randrange(min(len(b), 64))
		if k < .5:
			b[i] = r.randrange(256)
		elif k < .6:
			b[i:i + 4] = struct.pack(">I", r.choice([0, 1, 0x7fffffff, 0x80000000, 0xffffffff, r.getrandbits(32)]))
		elif k < .75:
			del b[i:i + r.choice([1, 4, 20, 100000])]
		elif k < .85:
			b[i:i] = b[i:i + r.choice([1, 4, 20])]
		else:
			b[i] ^= 0x80
	return bytes(b)


def evildelta(r, base):
	"""a delta that is none"""
	n = len(base)
	return r.choice([
		lambda: varint(n) + varint(5) + b"\x8f\xff\xff\xff",
		lambda: varint(n) + varint(5) + b"\xff\xff\xff\xff\xff\xff\xff\xff",
		lambda: varint(n) + varint(5) + b"\x91",
		lambda: varint(n) + varint(5) + b"\x9f\x00\x00\x00\x80\x05",
		lambda: varint(n) + varint(5) + b"\x9f\xff\xff\xff\x7f\x05",
		lambda: varint(n) + varint(0x7fffffff) + b"\x01a",
		lambda: varint(n) + varint(1 << 31) + b"\x01a",
		lambda: varint(n) + varint((1 << 32) + 1) + b"\x01a",
		lambda: varint(n) + b"\xff" * 30,
		lambda: varint(n) + varint(1) + b"\0",
		lambda: varint(n) + varint(3) + b"\x03ab",
		lambda: varint(n),
		lambda: b"\x80" * 9,
		lambda: b"",
	])()


def evilpack(r, store):
	"""a pack of an object that is no object, its index in order"""
	typ, body = "blob", b"base of it all\n"
	b = store.put(typ, body)
	p = b"PACK" + struct.pack(">II", 2, 3)
	at, crc = {}, {}

	def add(h, e):
		nonlocal p
		at[h], crc[h] = len(p), zlib.crc32(e)
		p += e
	add(b, objhdr(3, len(body)) + zlib.compress(body))
	bad = bytes(r.randrange(256) for _ in range(20))
	bad2 = bytes(r.randrange(256) for _ in range(20))
	k = r.randrange(8)
	d = mkdelta(body, body + b"x")
	if k < 3:
		d = evildelta(r, body)
		add(bad, objhdr(6, len(d)) + ofs(len(p) - 12) + zlib.compress(d))
	elif k == 3:	# a delta of itself, of what comes before the pack, of what comes after
		add(bad, objhdr(6, len(d)) + ofs(r.choice([0, len(p), len(p) + 1, 1 << 31, (1 << 32) - 1, 1 << 40, 1 << 70])) + zlib.compress(d))
	elif k == 4:
		add(bad, objhdr(7, len(d)) + bad + zlib.compress(d))
	elif k == 5:	# two, each of the other
		add(bad, objhdr(7, len(d)) + bad2 + zlib.compress(d))
		add(bad2, objhdr(7, len(d)) + bad + zlib.compress(d))
	elif k == 6:	# more, or less, than its header says
		add(bad, objhdr(3, r.choice([0, 1, 1 << 20, (1 << 31) - 1, 1 << 31, 1 << 33])) + zlib.compress(b"\0" * r.choice([2, 40000000])))
	else:
		add(bad, r.choice([objhdr(0, 1), objhdr(5, 1), b"\xff" * 40, b"\x90"]) + zlib.compress(b"a"))
	p += hashlib.sha1(p).digest()
	return p, mkidx(p, at, crc), [bad, bad2, b]


@kind
def gitpack(r):
	store = Store()
	hist = history(r, store, r.randint(1, 5))
	c, fs = hist[-1]
	refs = {"refs/heads/main": c, "refs/tags/t1": hist[0][0]}
	if r.random() < .5:
		refs["refs/tags/t2"] = store.put("tag", b"object %s\ntype commit\ntag t2\ntagger T <t@e> 1 +0000\n\nm\n" % c.hex().encode())
	head = b"ref: refs/heads/main\n" if r.random() < .8 else c.hex().encode() + b"\n"
	good = r.random() < .45
	hs = sorted(store)
	f, packs = layout(r, store, refs, head)
	evil = []
	if not good:
		ks = sorted(n for n in f if f[n] is not None and n != "config")
		if r.random() < .4:
			p, x, evil = evilpack(r, store)
			f["objects/pack/pack-e.pack"], f["objects/pack/pack-e.idx"] = p, x
		else:
			n = r.choice(ks) if not packs or r.random() < .4 else r.choice(packs) + r.choice([".pack", ".idx"])
			f[n] = damage(r, f[n])
	files = {"r/.git/" + n: b for n, b in f.items()}
	files["m"] = None
	if len(hs) > 25:
		hs = r.sample(hs, 25)
	l, want = reads(store, [h for h in evil if h in store] + hs)
	if not good:
		l += ["cat m/object/%s >/dev/null" % h.hex() for h in evil if h not in store]
	pre = "cmd/git/fs -m m r/.git >/dev/null\n"
	if not good:
		return Case(pre + "\n".join(l) + "\nls -l m/HEAD/tree m/tag m/branch/heads\ncmd/git/checkout -f r t\ncmd/git/log.sh r\necho", files)
	l += ["cat m/HEAD/tree/" + q(p) for p in sorted(fs)]
	want += b"".join(fs[p][1] for p in sorted(fs))
	l.append("for i in m/tag/* {cat $i/hash}")
	want += b"".join((c if n.endswith("t2") else refs[n]).hex().encode() + b"\n" for n in sorted(refs) if "tags" in n)
	l.append("cmd/git/log.sh r | grep '^commit'")
	want += b"".join(b"commit " + h.hex().encode() + b"\n" for h, _ in reversed(hist))
	return Case("load std\n" + pre + "\n".join(l), files, want)


# ---- gitwork

def parsetree(b):
	out, i = [], 0
	while i < len(b):
		s = b.index(b" ", i)
		z = b.index(b"\0", s)
		out.append((int(b[i:s], 8), b[s + 1:z], b[z + 1:z + 21]))
		i = z + 21
	return out


def flat(store, h, pre=""):
	fs = {}
	ents = parsetree(store[h][1])
	if ents != sorted(ents, key=tkey) or len({e[1] for e in ents}) != len(ents):
		raise ValueError("tree %s is not in git's order: %r" % (pre, [e[1] for e in ents]))
	for m, n, o in ents:
		if m == 0o40000:
			if not store[o][1]:
				raise ValueError("an empty tree in a tree")
			fs.update(flat(store, o, pre + n.decode() + "/"))
		else:
			fs[pre + n.decode()] = (m, store[o][1])
	return fs


def loosein(store, files):
	for n, b in files.items():
		p = n.split("/")
		if p[:3] == ["r", ".git", "objects"] and len(p) == 5 and len(p[3]) == 2:
			raw = zlib.decompress(b)
			hd, _, body = raw.partition(b"\0")
			typ, ln = hd.decode().split(" ")
			if int(ln) != len(body) or oid(typ, body).hex() != p[3] + p[4]:
				raise ValueError("object %s is not what its name says" % n)
			store[bytes.fromhex(p[3] + p[4])] = (typ, body)


def fsck(files):
	d = tempfile.mkdtemp()
	try:
		for n, b in files.items():
			if n.startswith("r/"):
				p = os.path.join(d, n)
				os.makedirs(os.path.dirname(p), exist_ok=True)
				with open(p, "wb") as f:
					f.write(b)
		for x in ("objects", "refs/heads"):
			os.makedirs(os.path.join(d, "r/.git", x), exist_ok=True)
		x = subprocess.run(["git", "-C", os.path.join(d, "r"), "fsck", "--strict"], capture_output=True)
		e = x.stderr.decode("utf-8", "replace")
		return e if x.returncode else None
	finally:
		shutil.rmtree(d)


# (the current directory goes with the name space: a cd in @{} alone is the script's)
class Work:
	"""the repository as the commands should have it"""

	def __init__(self, r):
		self.r = r
		self.store = Store()
		self.tree = {}		# the work tree
		self.dirs = set()	# the directories made
		self.index = {}
		self.heads = {}		# branch -> node
		self.cur = "main"
		self.nodes = []		# (files, parent node or None)
		self.l = []
		self.want = b""
		self.n = 0

	def head(self):
		return self.nodes[self.heads[self.cur]][0] if self.cur in self.heads else {}

	def do(self, cmd, ok):
		self.n += 1
		self.l.append("if {%s >/dev/null} {echo ok %d} {echo no %d}" % (cmd, self.n, self.n))
		self.want += b"%s %d\n" % (b"ok" if ok else b"no", self.n)

	def anc(self, a, b):
		while b is not None:
			if a == b:
				return True
			b = self.nodes[b][1]
		return False

	def under(self, fs, p):
		return [x for x in fs if p == "" or x == p or x.startswith(p + "/")]

	def at(self, p, cmd):
		"""the command with p named from one directory or another"""
		k = self.r.random()
		d = p.rpartition("/")[0]
		if k < .4 or p == "":
			return "%s r%s" % (cmd, "/" + q(p) if p else self.r.choice(["", "/", "/."]))
		if k < .6:
			return "@{pctl forkns; cd r; %s %s}" % (cmd, self.r.choice(["./", ""]) + q(p) if p[0] not in "-#" else "./" + q(p))
		if k < .75 and d and any(x.startswith(d + "/") for x in self.tree):
			return "@{pctl forkns; cd r/%s; %s ./%s}" % (q(d), cmd, q(p[len(d) + 1:]))
		if k < .9:
			ds = sorted({x.rpartition("/")[0] for x in self.tree if "/" in x})
			if ds:
				o = self.r.choice(ds)
				return "@{pctl forkns; cd r/%s; %s %s%s}" % (q(o), cmd, "../" * (o.count("/") + 1), q(p))
		return '@{pctl forkns; cd r; %s `{pwd}^/^%s}' % (cmd, q(p))

	def write(self):
		r = self.r
		if self.tree and r.random() < .5:
			p = r.choice(sorted(self.tree))
			m, b = self.tree[p]
		else:
			p = newpath(r, list(self.tree) + list(self.index) + list(self.head()))
			m, b = 0o100644, b""
		b = "".join(common.word(r) + "\n" for _ in range(r.randint(0, 5))).encode() if r.random() < .8 else b + b"more\n"
		if p in self.dirs:	# it may be there still, empty: cp would put the file in it
			return
		d = p.rpartition("/")[0]
		self.dirs |= {d[:i] for i in range(len(d) + 1) if d[i:i + 1] in ("", "/")}
		if d:
			self.l.append("mkdir -p r/" + q(d))
		self.l.append("cp f%d r/%s" % (len(self.files), q(p)))
		self.files["f%d" % len(self.files)] = b
		self.tree[p] = (m, b)

	def gone(self):
		if not self.tree:
			return
		p = self.r.choice(sorted(self.tree))
		self.n += 1
		self.l.append("mv r/%s j%d" % (q(p), self.n))
		d = p.rpartition("/")[0]	# left there, empty
		self.dirs |= {d[:i] for i in range(len(d) + 1) if d[i:i + 1] in ("", "/")}
		del self.tree[p]

	def add(self):
		r = self.r
		ps = sorted(self.tree) + sorted(set(self.index) - set(self.tree))
		ds = sorted({x.rpartition("/")[0] for x in self.tree if "/" in x})
		k = r.random()
		if k < .25:
			p = ""
		elif k < .4 and ds:
			p = r.choice(ds)
		elif ps and k < .95:
			p = r.choice(ps)
		else:
			p = "none"
		have, idx = self.under(self.tree, p), self.under(self.index, p)
		ok = bool(have or idx) or p == ""
		if ok:
			for x in idx:
				del self.index[x]
			for x in have:
				self.index[x] = self.tree[x]
		self.do(self.at(p, "cmd/git/add"), ok)

	def rm(self):
		r = self.r
		ps = sorted(self.index) + sorted({x.rpartition("/")[0] for x in self.index if "/" in x})
		p = r.choice(ps) if ps and r.random() < .95 else "none"
		c = r.random() < .4
		idx = self.under(self.index, p)
		for x in idx:
			del self.index[x]
			if not c:
				self.tree.pop(x, None)
		self.do(self.at(p, "cmd/git/rm" + (" -c" if c else "")), bool(idx))

	def commit(self):
		ok = self.index != self.head()
		if ok:
			self.nodes.append((dict(self.index), self.heads.get(self.cur)))
			self.heads[self.cur] = len(self.nodes) - 1
		self.do("cmd/git/commit -m %s r" % q("m%d" % self.n), ok)

	def branch(self):
		n = self.r.choice(["b1", "b2", "x/y", "a", "lib", "main"])
		if self.r.random() < .3:
			ok = n in self.heads and n != self.cur
			if ok:
				del self.heads[n]
			self.do("cmd/git/branch -d r " + n, ok)
			return
		clash = any(h.startswith(n + "/") or n.startswith(h + "/") for h in self.heads)
		ok = n not in self.heads and not clash and self.cur in self.heads
		if ok:
			self.heads[n] = self.heads[self.cur]
		if self.r.random() < .3:
			if ok:
				self.cur = n
			self.do("@{pctl forkns; cd r; cmd/git/checkout -b %s}" % n if self.r.random() < .5 else "cmd/git/checkout -b %s r" % n, ok)
		else:
			self.do("@{pctl forkns; cd r; cmd/git/branch . %s}" % n if self.r.random() < .5 else "cmd/git/branch r " + n, ok)

	def switch(self, new, force):
		"""whether the work tree can become new's; it does"""
		old = self.head()
		over = [p for p in new if p not in old and p in self.tree and self.tree[p][1] != new[p][1]]
		df = [p for p in new if p not in self.tree and any(q.startswith(p + "/") or p.startswith(q + "/")
			for q in self.tree if q not in old)]
		if df:
			if force:
				raise common.Skip()
			return False
		if not force:
			if self.index != old or over or any(self.tree.get(p, (0, None))[1] != old[p][1] for p in old):
				return False
		# a file both have is left as it is, its mode too
		kept = {} if force else {p: self.tree[p] for p in new if p in self.tree and old.get(p) == new[p]}
		for p in old:
			self.tree.pop(p, None)
		if force:
			# what was added and is not the new branch's is left, untracked
			pass
		self.tree.update(new)
		self.tree.update(kept)
		self.index = dict(new)
		return True

	def checkout(self):
		n = self.r.choice(sorted(self.heads) + ["none"] if self.heads else ["none"])
		force = self.r.random() < .3
		ok = n in self.heads
		if ok and n != self.cur:
			ok = self.switch(self.nodes[self.heads[n]][0], force)
			if ok:
				self.cur = n
		c = "cmd/git/checkout" + (" -f" if force else "")
		self.do("@{pctl forkns; cd r; %s %s}" % (c, n) if self.r.random() < .5 else c + " r " + n, ok)

	def merge(self):
		n = self.r.choice(sorted(self.heads) + ["none"] if self.heads else ["none"])
		ok = n in self.heads and self.cur in self.heads
		if ok and self.heads[n] != self.heads[self.cur]:
			t = self.heads[n]
			ok = self.anc(self.heads[self.cur], t) and self.switch(self.nodes[t][0], False)
			if ok:
				self.heads[self.cur] = t
		self.do("@{pctl forkns; cd r; cmd/git/merge %s}" % n if self.r.random() < .5 else "cmd/git/merge r " + n, ok)

	def check(self, x):
		f = x.files
		out, _, st = x.out.partition(b"==\n")
		if out != self.want:
			return "the commands' answers\nwant %r\ngot  %r" % (self.want, out)
		loosein(self.store, f)
		t = {n[2:]: b for n, b in f.items() if n.startswith("r/") and not n.startswith("r/.git/")}
		if t != {p: b for p, (_, b) in self.tree.items()}:
			return "the work tree: want %r got %r" % (sorted(self.tree), sorted(t))
		h = f.get("r/.git/HEAD")
		if h != b"ref: refs/heads/" + self.cur.encode() + b"\n":
			return "HEAD is %r, not %s" % (h, self.cur)
		refs = dict((l.split(b" ")[1].decode(), l.split(b" ")[0]) for l in f.get("r/.git/packed-refs", b"").split(b"\n") if l and l[:1] != b"#")
		refs.update((n[7:], b.strip()) for n, b in f.items() if n.startswith("r/.git/refs/"))
		if {n[11:] for n in refs if n.startswith("refs/heads/")} != set(self.heads):
			return "branches %r, not %r" % (sorted(refs), sorted(self.heads))
		first = []
		for n, i in self.heads.items():
			c = bytes.fromhex(refs["refs/heads/" + n].decode())
			while i is not None:
				if n == self.cur:
					first.append(b"commit " + c.hex().encode())
				hd = self.store[c][1].partition(b"\n\n")[0].split(b"\n")
				got = flat(self.store, bytes.fromhex(hd[0][5:].decode()))
				if got != self.nodes[i][0]:
					return "a commit of %s has %r, not %r" % (n, sorted(got), sorted(self.nodes[i][0]))
				ps = [l[7:] for l in hd if l.startswith(b"parent ")]
				i = self.nodes[i][1]
				if len(ps) != (i is not None):
					return "a commit of %s has %d parents" % (n, len(ps))
				if ps:
					c = bytes.fromhex(ps[0].decode())
		hd = self.head()
		want = {b" M " + p.encode() for p in hd if p in self.tree and self.tree[p][1] != hd[p][1]}
		want |= {b" D " + p.encode() for p in hd if p not in self.tree}
		want |= {b"?? " + p.encode() for p in self.tree if p not in hd}
		got = [l for l in st.split(b"\n") if l and not l.startswith(b"git/fs mounted")]
		if self.cur in self.heads and sorted(got) != sorted(list(want) + first):
			return "status and log: want %r got %r" % (sorted(list(want) + first), sorted(got))
		return fsck(f) if os.environ.get("CMDFUZZ_GIT") else None


@kind
def gitwork(r):
	w = Work(r)
	w.files = {}
	if r.random() < .6:
		hist = history(r, w.store, r.randint(1, 4))
		for i, (c, fs) in enumerate(hist):
			w.nodes.append((fs, i - 1 if i else None))
		refs = {}
		for n in ["main"] + r.sample(["b1", "b2", "x/y"], r.randint(0, 2)):
			w.heads[n] = r.randrange(len(hist))
			refs["refs/heads/" + n] = hist[w.heads[n]][0]
		f, _ = layout(r, w.store, refs, b"ref: refs/heads/main\n")
		w.files = {"r/.git/" + n: b for n, b in f.items()}
		w.index = dict(w.head())
		w.tree = {p: (0o100644, b) for p, (_, b) in w.index.items()}	# as put() makes them
		w.files.update(("r/" + p, b) for p, (_, b) in w.tree.items())
		w.files["r"] = None
	else:
		w.do("cmd/git/init r", True)
	ops = [w.write] * 5 + [w.gone, w.rm, w.branch, w.checkout, w.checkout, w.merge] + [w.add] * 5 + [w.commit] * 3
	for _ in range(r.randint(3, 16)):
		r.choice(ops)()
	return Case("load std\n" + "\n".join(w.l) + "\necho '=='\ncmd/git/status.sh r\ncmd/git/log.sh r | grep '^commit'\necho >/dev/null", w.files, check=w.check)
