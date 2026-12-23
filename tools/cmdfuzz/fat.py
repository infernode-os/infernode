#
# fat.py -- dossrv(4) against a model: a FAT volume made here, as another
# system would have left it, is mounted and worked on with the ordinary
# commands, and then read back by a checker of its own, which wants the files
# the model has and a volume with nothing wrong in it.
#

from common import Case, data, kind, q


def low(n):
	"""a name as FAT compares it"""
	return "".join(c.lower() if c < "\x80" else c for c in n)


class Volume:
	def __init__(self, bits, spc, clusters, rootents, nfat=2, resv=None):
		self.bits, self.spc, self.nfat = bits, spc, nfat
		self.resv = resv or (32 if bits == 32 else 1)
		self.rootsecs = 0 if bits == 32 else (rootents * 32 + 511) // 512
		self.rootents = 0 if bits == 32 else rootents
		self.fatsecs = ((clusters + 2) * bits // 8 + 1 + 511) // 512
		self.n = clusters + 2
		self.data0 = self.resv + nfat * self.fatsecs + self.rootsecs
		self.secs = self.data0 + clusters * spc
		self.b = bytearray(self.secs * 512)
		self.fat = [0] * self.n
		self.fat[0], self.fat[1] = (1 << min(bits, 28)) - 8, (1 << min(bits, 28)) - 1
		self.cl = spc * 512
		self.root = 0
		if bits == 32:
			self.root = 2
			self.fat[2] = self.eoc()

	def eoc(self):
		return (1 << min(self.bits, 28)) - 1

	def at(self, c):
		return (self.data0 + (c - 2) * self.spc) * 512

	def store(self, b, r):
		"""b in clusters taken here and there; the first of them"""
		free = [c for c in range(2, self.n) if self.fat[c] == 0]
		need = (len(b) + self.cl - 1) // self.cl
		if need == 0:
			return 0
		if r.random() < .5:
			cs = sorted(r.sample(free[:need * 3], need))
		else:
			cs = free[:need]
		for i, c in enumerate(cs):
			self.fat[c] = cs[i + 1] if i + 1 < need else self.eoc()
			x = b[i * self.cl:(i + 1) * self.cl]
			self.b[self.at(c):self.at(c) + len(x)] = x
		return cs[0]

	@staticmethod
	def entry(short, attr, start, size):
		return short + bytes([attr, 0, 0, 0, 0, 0, 0, 0, 0]) + (start >> 16).to_bytes(2, "little") + bytes([0x21, 0x43, 0x21, 0x50]) + (start & 0xffff).to_bytes(2, "little") + size.to_bytes(4, "little")

	def dirents(self, name, attr, start, size, k):
		base, dot, ext = name.rpartition(".")
		if not dot:
			base, ext = name, ""
		ok = "abcdefghijklmnopqrstuvwxyz0123456789_-"
		if 0 < len(base) <= 8 and len(ext) <= 3 and all(c in ok for c in base + ext) and bool(ext) == bool(dot):
			return self.entry(base.upper().ljust(8).encode() + ext.upper().ljust(3).encode(), attr, start, size)
		short = b"LONG~%-3d" % k + b"   "
		s = 0
		for c in short:
			s = ((s & 1) << 7 | s >> 1) + c & 255
		u = name.encode("utf-16-le")
		if len(u) % 26:
			u += b"\0\0"
			u += b"\xff" * (-len(u) % 26)
		out = b""
		n = len(u) // 26
		for i in range(n, 0, -1):
			x = u[(i - 1) * 26:i * 26]
			out += bytes([i | (0x40 if i == n else 0)]) + x[:10] + bytes([15, 0, s]) + x[10:22] + b"\0\0" + x[22:]
		return out + self.entry(short, attr, start, size)

	def fill(self, tree, r, me=None, up=0):
		"""the directory of a tree, its entries now and then with removed ones between"""
		out = b""
		if me is not None:
			out = self.entry(b".          ", 16, me, 0) + self.entry(b"..         ", 16, up, 0)
		for k, (n, v) in enumerate(tree.items()):
			while r.random() < .15:
				out += b"\xe5" + r.randbytes(10) + bytes([r.choice([15, 32])]) + bytes(20)
			if isinstance(v, dict):
				c = next(c for c in range(2, self.n) if self.fat[c] == 0)
				self.fat[c] = self.eoc()
				b = self.fill(v, r, c, me or 0)
				self.extend(c, b)
				out += self.dirents(n, 16, c, 0, k)
			else:
				out += self.dirents(n, 32, self.store(v, r), len(v), k)
		return out

	def extend(self, c, b):
		"""b as what the chain of the one cluster c holds"""
		for i in range(0, max(len(b), 1), self.cl):
			if i:
				n = next(x for x in range(2, self.n) if self.fat[x] == 0)
				self.fat[c], c = n, n
				self.fat[c] = self.eoc()
			x = b[i:i + self.cl]
			self.b[self.at(c):self.at(c) + len(x)] = x

	def image(self, tree, r):
		b = self.fill(tree, r)
		if self.bits == 32:
			self.extend(2, b)
		else:
			o = (self.data0 - self.rootsecs) * 512
			self.b[o:o + len(b)] = b
		h = bytearray(512)
		h[0:11] = b"\xeb\x58\x90MSWIN4.1"
		h[11:13] = (512).to_bytes(2, "little")
		h[13], h[16], h[21] = self.spc, self.nfat, 0xf8
		h[14:16] = self.resv.to_bytes(2, "little")
		h[17:19] = self.rootents.to_bytes(2, "little")
		h[32:36] = self.secs.to_bytes(4, "little")
		if self.bits == 32:
			h[36:40] = self.fatsecs.to_bytes(4, "little")
			h[44:48] = (2).to_bytes(4, "little")
		else:
			h[22:24] = self.fatsecs.to_bytes(2, "little")
		h[510:512] = b"\x55\xaa"
		self.b[0:512] = h
		f = bytearray(self.fatsecs * 512)
		for i, v in enumerate(self.fat):
			if self.bits == 12:
				k = i * 3 // 2
				w = int.from_bytes(f[k:k + 2], "little")
				w = w & 0x000f | v << 4 if i & 1 else w & 0xf000 | v
				f[k:k + 2] = w.to_bytes(2, "little")
			else:
				k = self.bits // 8
				f[i * k:(i + 1) * k] = v.to_bytes(k, "little")
		for i in range(self.nfat):
			o = (self.resv + i * self.fatsecs) * 512
			self.b[o:o + len(f)] = f
		return bytes(self.b)

	# and back

	def check(self, b):
		"""(tree, what is wrong with the volume)"""
		bad = []
		fats = [b[(self.resv + i * self.fatsecs) * 512:(self.resv + (i + 1) * self.fatsecs) * 512] for i in range(self.nfat)]
		if any(f != fats[0] for f in fats):
			bad.append("the FATs differ")
		f, fat = fats[0], []
		for i in range(self.n):
			if self.bits == 12:
				w = int.from_bytes(f[i * 3 // 2:i * 3 // 2 + 2], "little")
				fat.append(w >> 4 if i & 1 else w & 0xfff)
			else:
				k = self.bits // 8
				fat.append(int.from_bytes(f[i * k:(i + 1) * k], "little") & 0xfffffff)
		end = (1 << min(self.bits, 28)) - 8
		used = {}

		def chain(c, who):
			cs = []
			while c < end:
				if c < 2 or c >= self.n:
					bad.append("%s: cluster %d is none" % (who, c))
					break
				if c in used:
					bad.append("%s and %s share cluster %d" % (who, used[c], c))
					break
				used[c] = who
				cs.append(c)
				c = fat[c]
			return b"".join(b[self.at(c):self.at(c) + self.cl] for c in cs)

		def read(d, path, me, up):
			t, lfn, at = {}, [], 0
			for i in range(0, len(d), 32):
				e = d[i:i + 32]
				if e[0] == 0:
					break
				if e[0] == 0xe5:
					if lfn:
						bad.append("%s: a long name before a removed entry" % path)
					lfn = []
					continue
				if e[11] == 15:
					if e[0] & 0x40:
						if lfn:
							bad.append("%s: a long name with no file" % path)
						lfn = []
					elif not lfn or (lfn[-1][0] & 0x3f) != e[0] + 1:
						bad.append("%s: long name out of order" % path)
					lfn.append(e)
					continue
				s = 0
				for c in e[:11]:
					s = ((s & 1) << 7 | s >> 1) + c & 255
				x = e[8:11].decode("latin-1").rstrip()
				name = low(e[:8].decode("latin-1").rstrip() + ("." + x if x else ""))
				if any(c < 32 for c in e[:11]):
					bad.append("%s: short name %r" % (path, e[:11]))
				if lfn:
					if (lfn[-1][0] & 0x3f) != 1 or any(x[13] != s for x in lfn):
						bad.append("%s: %r has another's long name" % (path, name))
					else:
						u = b"".join(x[1:11] + x[14:26] + x[28:32] for x in reversed(lfn))
						name = u.decode("utf-16-le", "replace").split("\0")[0]
					lfn = []
				start = int.from_bytes(e[26:28], "little") | (int.from_bytes(e[20:22], "little") << 16 if self.bits == 32 else 0)
				size = int.from_bytes(e[28:32], "little")
				if name in (".", ".."):
					if start != (me if name == "." else up):
						bad.append("%s/%s is %d" % (path, name, start))
					continue
				if low(name) in map(low, t):
					bad.append("%s: two of %r" % (path, name))
				if e[11] & 16:
					t[name] = read(chain(start, path + "/" + name), path + "/" + name, start, me or 0)
				else:
					x = chain(start, path + "/" + name) if start else b""
					if len(x) < size or len(x) - size >= self.cl:
						bad.append("%s/%s: %d bytes in %d of clusters" % (path, name, size, len(x)))
					t[name] = x[:size]
			if lfn:
				bad.append("%s: a long name with no file" % path)
			return t
		if self.bits == 32:
			d = chain(2, "/")
		else:
			o = (self.data0 - self.rootsecs) * 512
			d = b[o:self.data0 * 512]
		t = read(d, "", None, 0)
		lost = [c for c in range(2, self.n) if fat[c] and c not in used]
		if lost:
			bad.append("%d clusters lost, %d the first" % (len(lost), lost[0]))
		return t, bad


NAMES = ["a", "b.c", "readme.txt", "x1", "file", "A long name.txt", "Mixed.Case", "a b", "sixteen chars ok", "thirteen_char", "thirteen__char", "twenty-six characters long", "é", "日本語.txt",
	"\u0100", "\u0100bcd", "\u0165x", "\u01e5", "🚀", "🚀 launch.log", "a.b.c", ".profile", "x+y=z", "n" * 60, "m" * 120 + ".long", "z" * 190, "w" * 251,
	"alongn~1.txt", "mixed~1.cas"]		# what two of the long names are kept as


def flat(t, p=""):
	o = {}
	for n, v in t.items():
		o[p + n] = None if isinstance(v, dict) else v
		if isinstance(v, dict):
			o.update(flat(v, p + n + "/"))
	return o


def differ(got, want):
	got, want = flat(got), flat(want)
	if got == want:
		return None
	return "missing %r, not there %r, wrong %r" % (sorted(set(want) - set(got))[:3], sorted(set(got) - set(want))[:3],
		[(n, got[n] and len(got[n]), want[n] and len(want[n])) for n in want if n in got and got[n] != want[n]][:3])


@kind
def dos(r):
	"""a FAT volume worked on through dossrv(4)"""
	bits = r.choice([12, 16, 32, 32])
	full = r.random() < .12
	v = Volume(bits, r.choice([1, 2, 4]) if bits != 16 else 1, 4100 if bits == 16 else 30 if full else 700, 64 if full else 512, r.choice([1, 2, 2, 3]))

	def body(big=True):
		return r.randbytes(r.choice([0, 1, 511, 512, 513, 1024, 2048, 3000, 9000][:9 if big and not full else 5])) if r.random() < .6 else data(r)[:9000]

	def tree(depth):
		t = {}
		for n in r.sample(NAMES, r.randint(0, 4)):
			t[n] = tree(depth + 1) if depth < 3 and r.random() < .4 else body(False)
		return t
	t = tree(0) if not full else {}
	img = v.image(t, r)
	files = {"in": img, "out/": None}
	s = ["load std", "mkdir m", "dossrv -f in -m m"]
	nd = [0]

	def put(b):
		nd[0] += 1
		n = "d%d" % nd[0]
		files[n] = b
		return n

	def dirs(t, p=""):
		o = [(p, t)]
		for n, x in t.items():
			if isinstance(x, dict):
				o += dirs(x, p + n + "/")
		return o
	for _ in range(r.randint(1, 14)):
		p, d = r.choice(dirs(t))
		fs = [n for n in d if not isinstance(d[n], dict)]
		op = r.randrange(12)
		new = r.choice(NAMES)
		if op == 0 or (not fs and op > 3):
			if new not in d and p.count("/") < 5:
				d[new] = {}
				s.append("mkdir " + q("m/" + p + new))
		elif op == 1:		# many at once: a directory of more than one cluster
			n = r.choice([3, 20, 40])
			if p == "" and bits != 32:
				n = 3
			base = r.choice(["f", "file with a long name ", "g" * 25])
			b = body(False)[:600]
			for i in range(n):
				d["%s%d" % (base, i)] = b
			s.append("for i in %s {cp %s %s^$i}" % (" ".join(map(str, range(n))), put(b), q("m/" + p + base)))
		elif op in (2, 3):
			if isinstance(d.get(new), dict):
				continue
			d[new] = body()
			s.append("cp %s %s" % (put(d[new]), q("m/" + p + new)))
		elif op == 4:
			n = r.choice(fs)
			x = body()
			d[n] += x
			s.append("cat %s >> %s" % (put(x), q("m/" + p + n)))
		elif op in (5, 6):
			n = r.choice(fs)
			del d[n]
			s.append("rm " + q("m/" + p + n))
		elif op in (7, 8):
			n = r.choice(list(d))
			if new in d:
				continue
			d[new] = d.pop(n)
			s.append("mv %s %s" % (q("m/" + p + n), q("m/" + p + new)))
		elif op == 9:		# removed while it is open, and something made before it is written
			n = r.choice(fs)
			if new == n or isinstance(d.get(new), dict):
				continue
			del d[n]
			d[new] = body()
			s.append("{rm %s; cp %s %s; cat %s >[2] /dev/null} >> %s" % (q("m/" + p + n), put(d[new]), q("m/" + p + new), put(body()), q("m/" + p + n)))
		elif op == 10:		# written anew while it is open to be added to
			n = r.choice(fs)
			b, x = body(), body()
			if not x:
				continue
			o = len(d[n])
			d[n] = (b.ljust(o, b"\0"))[:o] + x + b[o + len(x):]
			s.append("{cp %s %s; cat %s} >> %s" % (put(b), q("m/" + p + n), put(x), q("m/" + p + n)))
		elif op == 11:
			n = r.choice(list(d))
			if isinstance(d[n], dict):
				del d[n]
				s.append("rm -r " + q("m/" + p + n))
	for _ in range(r.randint(0, 2)):	# up from a directory, by the server's own ".."
		p, d = r.choice(dirs(t))
		if p.count("/") and not full:
			s.append("here = `{pwd}; cd %s; %scd $here" % (q("m/" + p[:-1]), "cd ..; ls > /dev/null; " * r.randint(1, p.count("/"))))
	if not full:
		s.append("fs write out m >[2] /dev/null")
	s.append("unmount m")

	def check(res):
		if b"exception" in res.err or b"panic" in res.err:
			return "dossrv: %r" % res.err[-300:]
		got, bad = v.check(res.files["in"])
		if bad:
			return "the volume: " + "; ".join(bad[:3])
		if full:
			return None
		e = differ(got, t)
		if e:
			return "on the volume: " + e
		seen = {n[4:]: b for n, b in res.files.items() if n.startswith("out/") and b is not None}
		want = {n: b for n, b in flat(t).items() if b is not None}
		if seen != want:
			return "as read: missing %r, not there %r, wrong %r" % (sorted(set(want) - set(seen))[:3], sorted(set(seen) - set(want))[:3], [n for n in want if n in seen and want[n] != seen[n]][:3])
	return Case("\n".join(s), files, check=check)


@kind
def dosbad(r):
	"""a damaged FAT volume: dossrv(4) refuses it or goes on serving it"""
	bits = r.choice([12, 16, 32, 32])
	v = Volume(bits, r.choice([1, 2, 4]) if bits != 16 else 1, 4100 if bits == 16 else 300, r.choice([64, 512]), r.choice([1, 2]))

	def tree(depth):
		return {n: tree(depth + 1) if depth < 3 and r.random() < .4 else data(r)[:3000] for n in r.sample(NAMES, r.randint(1, 5))}
	t = tree(0)
	b = bytearray(v.image(t, r))
	used = [c for c in range(2, v.n) if v.fat[c]] or [2]
	for _ in range(r.choice([1, 1, 2, 5, 20, 60])):
		k = r.random()
		if k < .12:
			at = r.choice([0, 1, 2, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 32, 33, 34, 35, 36, 37, 38, 39, 44, 45, 46, 47, 48, 49, 510])
		elif k < .4:		# a link of a chain
			at = (v.resv + r.randrange(v.nfat) * v.fatsecs) * 512 + r.choice(used) * bits // 8 + r.randrange(2)
		elif k < .6 and bits != 32:
			at = (v.data0 - v.rootsecs) * 512 + 32 * r.randrange(12) + r.choice([0, 11, 13, 20, 22, 24, 25, 26, 27, 28, 31, r.randrange(32)])
		else:
			at = v.at(r.choice(used[:12])) + 32 * r.randrange(16) + r.choice([0, 11, 13, 20, 21, 22, 24, 25, 26, 27, 28, 31, r.randrange(32)])
		if at < len(b):
			b[at] = r.choice([0, 0, 1, 2, 3, 15, 16, 32, 46, 47, 64, 65, 127, 128, 229, 255, r.choice(used) & 255, r.randrange(256)])
	if r.random() < .1:
		b = b[:r.randrange(len(b))]
	n = q("m/" + r.choice(list(t)))
	s = ["du -a m", "ls -l m", "fs write out m", "cat %s" % n, "cat d >> %s" % n, "cp d %s/new" % n, "mkdir m/newdir", "cp d m/newdir/%s" % q(r.choice(NAMES)),
		"rm -r %s" % n, "rm -r m/newdir", "mv %s m/moved" % n, "cp d m/moved", "cd %s; cd ..; ls" % n]
	r.shuffle(s)
	line = "load std\nmkdir m\nhere = `{pwd}\nif {dossrv -f in -m m >[2] mounterr} {\n%s\nls -d m > alive\nunmount m\n}" % "\n".join("{%s} > /dev/null >[2] /dev/null; cd $here" % x for x in s[:r.randint(3, len(s))])

	def check(res):
		err = res.err + (res.files.get("mounterr") or b"")
		if b"exception" in err or b"panic" in err or b"Broken" in err:
			return "dossrv: %r" % err[-300:]
		if res.files.get("canary") != b"keep\n":
			return "the canary is gone"
		if "alive" in res.files and res.files["alive"] != b"/\n":
			return "the server has gone"
	return Case(line, {"in": bytes(b), "d": data(r)[:4000], "out/": None, "canary": b"keep\n"}, check=check)
