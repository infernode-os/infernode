#
# filters.py -- the text filters of section 1, each held to a model written
# from its manual page (not from its source).
#

import struct
import zlib
import rx
from common import ALPHA, ODD, Case, Skip, data, joinlines, kind, line, q, splitlines, text, word


def out(ls):
	return "".join(l + "\n" for l in ls).encode()


def few(r, n=10):
	"""lines over so few letters that many are the same"""
	return [r.choice(["", "a", "b", "ab", "a b", "a\tb", "abc", "é", "B", "aa", "日", "a0"]) + r.choice(["", "", "b", " "])
		for _ in range(r.randint(0, n))]


def infile(r, files, name="f"):
	"""sometimes a file named, sometimes standard input"""
	if r.random() < .5:
		return "", "in"
	return " " + name, name


@kind
def sort(r):
	nflag, rflag = r.random() < .5, r.random() < .4
	if nflag:
		ls = [r.choice(["", " ", "+", "-", "-"]) + str(r.choice([0, 1, 2, 10, 9, 7, 2147483647, 2147483648, 4294967297, 123456789012, r.randint(0, 99)]))
			+ r.choice(["", " a", " b", "x"]) for _ in range(r.randint(0, 12))]
	else:
		ls = few(r) + [line(r) for _ in range(r.randint(0, 5))]
	fl = ("-n " if nflag else "") + ("-r " if rflag else "")
	arg, name = infile(r, None)

	def num(s):
		s = s.strip(" ")
		i = 1 if s[:1] in "+-" and s else 0
		while i < len(s) and s[i].isdigit():
			i += 1
		return int(s[:i])

	def model(f):
		l = splitlines(f[name])
		return out(sorted(l, key=num if nflag else None, reverse=rflag)), True
	return Case("sort " + fl + arg, {name: joinlines(r, ls)}, remake=model)


@kind
def uniq(r):
	u, d = r.random() < .3, r.random() < .3
	ls = [l for l in few(r) for _ in range(r.choice([1, 1, 2, 3]))]
	arg, name = infile(r, None)

	def model(f):
		o, l = [], splitlines(f[name])
		i = 0
		while i < len(l):
			j = i
			while j < len(l) and l[j] == l[i]:
				j += 1
			if u == d or (u and j - i == 1) or (d and j - i > 1):
				o.append(l[i])
			i = j
		return out(o), True
	return Case("uniq " + ("-u " if u else "") + ("-d" if d else "") + arg, {name: joinlines(r, ls)}, remake=model)


@kind
def comm(r):
	hide = r.choice(["", "", "-1", "-2", "-3", "-12", "-13", "-23", "-123"])

	def model(f):
		a, b = sorted(splitlines(f["f1"])), sorted(splitlines(f["f2"]))
		lead = ["", "" if "1" in hide else "\t", ("" if "1" in hide else "\t") + ("" if "2" in hide else "\t")]
		o = []
		while a or b:
			if b and (not a or b[0] < a[0]):
				c, l = 2, b.pop(0)
			elif a and (not b or a[0] < b[0]):
				c, l = 1, a.pop(0)
			else:
				c, l = 3, a.pop(0)
				b.pop(0)
			if str(c) not in hide:
				o.append(lead[c - 1] + l)
		return out(o), True
	fs = {n: joinlines(r, sorted(few(r))) for n in ("f1", "f2")}
	return Case("comm %s f1 f2" % hide, fs, remake=model)


@kind
def cut(r):
	byfield = r.random() < .6
	delim = r.choice(["\t", ":", " ", "é", ","])
	sflag = byfield and r.random() < .3
	spec = []
	for _ in range(r.randint(1, 3)):
		a = r.randint(1, 6)
		b = a + r.randint(0, 4)
		spec.append(r.choice([(a, a, "%d" % a), (a, b, "%d-%d" % (a, b)), (a, 1 << 40, "%d-" % a), (1, b, "-%d" % b)]))

	def model(f):
		def sel(l):
			return [x for i, x in enumerate(l, 1) if any(a <= i <= b for a, b, _ in spec)]
		o = []
		for l in splitlines(f["in"]):
			if not byfield:
				o.append("".join(sel(l)))
			elif delim in l:
				o.append(delim.join(sel(l.split(delim))))
			elif not sflag:
				o.append(l)
		return out(o), True
	c = "cut " + ("-f " if byfield else "-c ") + ",".join(s for _, _, s in spec)
	if byfield and (delim != "\t" or r.random() < .3):
		c += " -d " + q(delim)
	if sflag:
		c += " -s"
	return Case(c, {"in": joinlines(r, [line(r) for _ in range(r.randint(0, 6))], 0)}, remake=model)


@kind
def tr(r):
	cflag, dflag, sflag = r.random() < .3, r.random() < .3, r.random() < .4
	chars = "abcdefxyzABC019 \n\t-\\é日"

	def spec(n):
		"""(what is written, the characters it stands for)"""
		s, l = "", []
		for i in range(r.randint(1, n)):
			c = r.choice(chars)
			e = c
			if c in "\\" or c == "-":
				e = "\\" + c
			elif r.random() < .15:
				e = "\\%03o" % ord(c) if ord(c) < 256 else "\\x%06x" % ord(c)
			if l and r.random() < .3 and l[-1] <= ord(c):
				s += "-" + e
				l += range(l[-1] + 1, ord(c) + 1)
				if ord(c) == l[-1] and not range(l[-1] + 1, ord(c) + 1):
					pass
			else:
				s += e
				l.append(ord(c))
		if cflag and r.random() < .3:
			s, l = "\\000-\\177", list(range(128))
		return s, l
	s1, l1 = spec(5)
	s2, l2 = spec(5)
	args = [s1]
	if dflag == sflag or sflag:
		args.append(s2)
	if not dflag and len(args) < 2:
		args.append(s2)

	def model(f):
		s = f["in"].decode()
		set1, o = set(l1), []
		if dflag:
			s = [c for c in s if (ord(c) in set1) == cflag]
		elif cflag:
			low = sorted(set1)

			def m(c):
				if ord(c) in set1:
					return c
				k = ord(c) - sum(1 for x in low if x < ord(c))
				return chr(l2[k] if k < len(l2) else l2[-1])
			s = [m(c) for c in s]
		else:
			t = {}
			for i, c in enumerate(l1):
				to = l2[i] if i < len(l2) else l2[-1]
				if t.setdefault(c, to) != to:
					return None, False
			s = [chr(t.get(ord(c), ord(c))) for c in s]
		for c in s:
			if sflag and o and o[-1] == c and ord(c) in l2:
				continue
			o.append(c)
		return "".join(o).encode(), True
	fl = "".join(f for f, on in (("c", cflag), ("d", dflag), ("s", sflag)) if on)
	body = "".join(r.choice(chars) * r.choice([1, 1, 2]) for _ in range(r.randint(0, 40)))
	return Case("tr " + ("-" + fl + " " if fl else "") + "-- "[:3 if s1[:1] == "-" else 0] + " ".join(q(a) for a in args), {"in": body.encode()}, remake=model)


@kind
def grep(r):
	alpha = "abc" + r.choice(["é", "x", ".", "*", "-", " "])
	t = rx.gen(r, alpha, 3)
	pat, t = rx.text(t)
	fl = "".join(f for f in "nvlLs" if r.random() < .15)
	fold = r.random() < .15 and "\\" not in pat
	if "l" in fl and "L" in fl:
		fl = fl.replace("L", "")
	nf = r.choice([0, 1, 2])
	names = ["f%d" % i for i in range(nf)] or ["in"]

	def body():
		return joinlines(r, ["".join(r.choice(alpha + alpha.upper()[:2] * fold) for _ in range(r.randint(0, 6)))
			for _ in range(r.randint(0, 6))])

	def model(f):
		o, any_ = [], False
		for n in names:
			hit = False
			for i, l in enumerate(splitlines(f[n]), 1):
				if (rx.match(t, l, fold=fold) is not None) == ("v" in fl):
					continue
				hit = True
				if "s" in fl or "l" in fl or "L" in fl:
					continue
				o.append(("%s:" % n if nf > 1 else "") + ("%d:" % i if "n" in fl else "") +
					(" " if nf > 1 else "") + l)
			any_ |= hit
			if "s" not in fl and (("l" in fl and hit) or ("L" in fl and not hit)):
				o.append(n if nf else "stdin")
		return out(o), any_
	a = "".join(" -" + c for c in fl) + (" -i" if fold else "")
	return Case("grep%s -- %s %s" % (a, q(pat), " ".join(names if nf else [])) if pat[0] == "-" else
		"grep%s %s %s" % (a, q(pat), " ".join(names if nf else [])), {n: body() for n in names}, remake=model)


@kind
def wc(r):
	opts = "".join(c for c in "lwcb" if r.random() < .4)
	names = r.choice([["in"], ["f0"], ["f0", "f1"]])

	def model(f):
		o, tot = [], [0] * 4
		for n in names:
			s = f[n].decode()
			c = [s.count("\n"), len(s.replace("\t", " ").replace("\n", " ").split(" ")) - s.replace("\t", " ").replace("\n", " ").split(" ").count(""),
				len(s), len(f[n])]
			tot = [a + b for a, b in zip(tot, c)]
			o.append((c, n if n != "in" else ""))
		if len(names) > 1:
			o.append((tot, "total"))
		ls = []
		for c, n in o:
			l = "".join(" %7d" % v for v, k in zip(c, "lwcb") if k in (opts or "lwc"))
			ls.append((l + (" " + n if n else ""))[1:])
		return out(ls), True
	return Case("wc " + ("-" + opts + " " if opts else "") + " ".join(n for n in names if n != "in"),
		{n: text(r) for n in names}, remake=model)


@kind
def tail(r):
	unit = r.choice(["l", "c", "n", "C"])
	n = r.choice([0, 1, 2, 3, 10, r.randint(0, 9000) if unit in "cC" else r.randint(0, 300)])
	plus = r.random() < .4
	rev = unit in "ln" and not plus and r.random() < .25
	if unit in "lc":
		arg = ("+" if plus else "-") + str(n) + unit + ("r" if rev else "")
	else:
		arg = "-" + unit.lower() + " " + ("+" if plus else "") + str(n)
		if rev:
			arg = "-r " + arg
	name = r.choice(["in", "f"])
	bytes_ = unit in "cC"
	b = data(r) if r.random() < .5 else (text(r, 400) if r.random() < .3 else text(r, nl=8))
	if rev and n == 0:
		n = 1
		arg = "-1r"

	def model(f):
		b = f[name]
		if bytes_:
			return (b[n:] if plus else b[max(0, len(b) - n):]), True
		ls = b.split(b"\n")
		end = ls.pop()
		ls = [l + b"\n" for l in ls] + ([end] if end else [])
		if plus:
			return b"".join(ls[max(0, n - 1):]), True
		ls = ls[len(ls) - n:] if n < len(ls) else ls
		if n == 0:
			ls = []
		if rev:
			ls = [l if l.endswith(b"\n") else l + b"\n" for l in reversed(ls)]
		return b"".join(ls), True
	return Case("tail " + arg + (" f" if name == "f" else ""), {name: b}, remake=model)


@kind
def cmp(r):
	a = data(r)
	b = a
	k = r.random()
	if k < .5 and a:
		b = bytearray(a)
		for _ in range(r.choice([1, 2])):
			b[r.randrange(len(b))] = r.randrange(256)
		b = bytes(b)
	if r.random() < .3:
		b = b[:r.randint(0, len(b))]
	fl = r.choice(["", "", "-l", "-s", "-L"])
	at = [r.randint(0, 20) for _ in range(r.choice([0, 0, 1, 2]))]
	ats = " ".join(r.choice(["%d", "0x%x", "0%o"]) % x for x in at)

	def model(f):
		a, b = f["f1"][(at + [0, 0])[0]:], f["f2"][(at + [0, 0])[1]:]
		o = []
		for i in range(min(len(a), len(b))):
			if a[i] != b[i]:
				if fl == "-l":
					o.append("%6d 0x%.2x 0x%.2x" % (i + 1, a[i], b[i]))
					continue
				if fl != "-s":
					o.append("f1 f2 differ: char %d" % (i + 1) + (" line %d" % (a[:i].count(b"\n") + 1) if fl == "-L" else ""))
				return out(o), False
		if len(a) != len(b) and fl != "-s":
			o.append("EOF on %s after %d bytes" % (("f2", len(b)) if len(a) > len(b) else ("f1", len(a))))
		return out(o), a == b
	return Case("cmp %s f1 f2 %s" % (fl, ats), {"f1": a, "f2": b}, remake=model)


@kind
def names(r):
	def path():
		return r.choice(["", "/", "//", "#", "#c", "./"]) + "/".join(r.choice(["a", "b", "..", ".", "", "é", "x.b", "#c"]) for _ in range(r.randint(1, 6)))
	p = path()
	k = r.randrange(3)
	if k == 0:
		if not p.startswith("#"):
			root = p[:1] == "/"
			o = []
			for e in p.split("/"):
				if e in ("", "."):
					continue
				if e == "..":
					if o and o[-1] != "..":
						o.pop()
						continue
					if root:
						continue
				o.append(e)
			w = ("/" if root else "") + "/".join(o) or "."
			if w[0] == "#":
				w = "./" + w	# a file's name is not made a device's
		else:
			w = None
		return Case("cleanname -- " + q(p), want=None if w is None else out([w]), ok=True)
	if k == 1:
		suf = r.choice(["", ".b", "b", "a"])
		w = p[p.rfind("/") + 1:]
		if suf and w.endswith(suf):
			w = w[:len(w) - len(suf)]
		return Case("basename -- " + q(p) + (" " + suf if suf else ""), want=out([w]), ok=True)
	i = p.rfind("/")
	w = p[:i] if i > 0 else ("/" if i == 0 else ".")
	return Case("basename -d -- " + q(p), want=out([w]), ok=True)


@kind
def filepat(r):
	"""filepat(2) by sh-std's ~: patterns and names of few characters, and some that a matcher which tries every way would not finish"""
	alpha = "ab" + r.choice(["é", "*", "[", "-", "\\", "]"])
	els, pat = [], ""
	for _ in range(r.randint(0, 6)):
		k = r.random()
		if k < .3:
			els.append(None)
			pat += "*"
		elif k < .4:
			els.append(lambda c: True)
			pat += "?"
		elif k < .6:
			neg = r.random() < .3
			rs, t = [], ""
			for _ in range(r.randint(1, 3)):
				a, b = r.choice("abcxé" + alpha[2] * 2), r.choice("abcxé")
				if r.random() < .6 or a > b:
					b = a
				rs.append((a, b))
				t += ("\\" + a if a in "-]\\" else a) + ("-" + b if a != b else "")
			els.append(lambda c, rs=rs, neg=neg: any(a <= c <= b for a, b in rs) != neg)
			pat += "[" + "^" * neg + t + "]"
		else:
			c = r.choice(alpha)
			els.append(lambda x, c=c: x == c)
			pat += "\\" + c if c in "*?[\\" or r.random() < .1 else c
	if r.random() < .05:
		els = [None, lambda c: c == "a"] * r.randint(6, 12) + [lambda c: c == "z"]
		pat = "*a" * (len(els) // 2) + "z"
		name = "a" * 60 + r.choice(["", "z"])
	else:
		name = "".join(r.choice(alpha) for _ in range(r.randint(0, 7)))
	at = {0}
	for e in els:
		at = {j for i in at for j in range(i, len(name) + 1)} if e is None else {i + 1 for i in at if i < len(name) and e(name[i])}
	return Case("load std; if {~ %s %s} {echo yes} {echo no}" % (q(name), q(pat)), want=b"yes\n" if len(name) in at else b"no\n", ok=True)


@kind
def strings(r):
	b = b"".join(r.choice([word(r, 90, punct=0).encode(), bytes([r.choice([0, 1, 7, 10, 13, 127])]) * r.randint(1, 3), b"abc def"])
		for _ in range(r.randint(0, 9)))

	def model(f):
		s = f["in"].decode()
		o, off, start, buf = [], 0, 0, ""
		for c in s + "\0":
			# 00A0 to FFFF by the page; runes past them print too
			if " " <= c <= "~" or c >= "\u00a0":
				if not buf:
					start = off
				buf += c
				if len(buf) == 70:
					o.append("%8d: %s ..." % (start, buf))
					buf = ""
			else:
				if len(buf) >= 6:
					o.append("%8d: %s" % (start, buf))
				buf = ""
			off += len(c.encode())
		return out(o), True
	return Case("strings", {"in": b}, remake=model)


@kind
def fmt(r):
	"""filling keeps every word in order, no line of several words is over the
	length, and a second run changes nothing"""
	n = r.choice([20, 40, 70, 10])
	b = text(r, 14, 0, odd=.05)
	ind = r.choice([0, 0, 0, 4])

	def check(res):
		o, o2 = res.out, res.files.get("o2", b"")
		if o.split() != b.split():
			return "words changed"
		if not ind and o != o2:	# -i puts its indent before what is there
			return "not idempotent"
		for l in o.decode().split("\n"):
			if len(l.expandtabs(8)) > n and len(l.split()) > 1:
				return "line over %d: %r" % (n, l)
		return None
	i = " -i %d" % ind if ind else ""
	return Case("fmt -l %d%s > o1; cat o1; fmt -l %d%s o1 > o2" % (n, i, n, i), {"in": b}, ok=True, check=check)


@kind
def sums(r):
	import hashlib
	b = data(r, 20000)
	k = r.choice(["md5sum", "sha1sum", "sum"])
	if k == "sum":
		# with its length after it
		n = struct.pack(">I", len(b) ^ 0xCC55CC55)
		h = ~zlib.crc32(b + n, 0xFFFFFFFF) & 0xFFFFFFFF
		return Case("sum f", {"f": b}, want=b"%08x %6d f\n" % (h, len(b)), ok=True)
	h = getattr(hashlib, k[:-3])(b).hexdigest()
	return Case(k + " f", {"f": b}, want=("%s\tf\n" % h).encode(), ok=True)


@kind
def copies(r):
	"""programs that must give back exactly what they are given"""
	b = data(r, 20000)
	c = r.choice(["cat", "cat f", "tee t", "cat | cat", "dd -quiet 1", "cp f t; cat t", "read 100000", "cat in f"])
	if c.startswith("dd"):
		c = "dd -if f -bs %d" % r.choice([1024, 512, 100, 8192])
	if c.startswith("read"):
		c = "read %d" % r.randint(0, 9000)
		n = int(c.split()[1])
		return Case(c, {"in": b}, want=b[:n], ok=bool(b[:n]))
	return Case(c, {"in": b, "f": b}, want=b + b if c == "cat in f" else b, ok=True)


@kind
def read(r):
	"""read(1): one read after another of an open file, each where it says"""
	b = data(r, 2000)
	at, s, want = 0, ["load std", "{"], b""
	for _ in range(r.randint(1, 6)):
		bad = r.random() < .1
		n = r.choice([0, 1, 5, 100, 3000, r.randint(0, 2000)])
		f, o = r.choice(["", "", "-o", "-e", "-r"]), r.randint(-50, 2100)
		if f == "-e":
			o = -r.randint(0, 2100)
		c, to, ok = "read ", at, True
		if f:
			c += "%s %d " % (f, o)
			to = {"-o": 0, "-e": len(b), "-r": at}[f] + o
			ok = to >= 0
		c += r.choice(["abc", "1x", "''", "-1", "3 4", "99999999999", "16r10"]) if bad else str(n)
		s.append("if {%s} {echo Y} {echo N}" % c)
		if bad or not ok:
			want += b"N\n"
			continue
		at = to
		got = b[at:at + n]
		at += len(got)
		want += got + (b"Y\n" if got or n == 0 else b"N\n")
	s.append("} < f")
	return Case("\n".join(s), {"f": b}, want=want)


@kind
def seq(r):
	a, i, z = r.randint(0, 30), r.choice([1, 1, 2, 5, -1, -3]), r.randint(0, 30)
	w = r.random() < .3
	l = list(range(a, z + (1 if i > 0 else -1), i))
	if w:
		m = max(len(str(x)) for x in l) if l else 0
		ls = ["%0*d" % (m, x) for x in l]
	else:
		ls = [str(x) for x in l]
	return Case("seq %s%d %d %d" % ("-w " if w else "", a, i, z), want=out(ls), ok=True)


DDSIZES = [1, 2, 3, 7, 10, 64, 100, 512, 1000]


XDWIDTH = dict(zip([a + b for a in "1248" for b in "odx"], [3, 3, 2, 6, 5, 4, 11, 10, 8, 22, 20, 16]))


def xdump(b, fmts, base, swab, repeats):
	"""xd(1): fmts are (width, style); a column begins where the widest format has it"""
	pos = [0] * 16
	for w, st in fmts:
		at = 0
		for i in range(0, 16, w):
			if pos[i] < at:
				d = at - pos[i]
				pos[i:] = [x + d for x in pos[i:]]
			at = pos[i] + (2 if st == "c" else XDWIDTH[str(w) + st]) + 1
	o, off, prev, star = "", 0, None, False
	while True:
		n = len(b[off:off + 16])
		l = b[off:off + 16] + bytes(16 - n)
		if swab:
			l = b"".join(l[i:i + 4][::-1] for i in range(0, 16, 4))
		if n == 16 and repeats:
			if l == prev:
				o += "" if star else "*\n"
				star = True
				off += 16
				continue
			prev, star = l, False
		for k, (w, st) in enumerate(fmts):
			t = ""
			for i in range(0, n, w):
				t = t.ljust(pos[i]) if i else t
				if st == "c":
					t += {9: "\\t", 13: "\\r", 10: "\\n", 8: "\\b"}.get(l[i]) or ("%c" if 32 <= l[i] < 127 else "%.2x") % l[i]
				else:
					t += format(int.from_bytes(l[i:i + w], "big"), st).rjust(XDWIDTH[str(w) + st], "0")
			o += format(off, base).rjust(7, " " if k else "0") + " " + t + "\n"
		off += n
		if n < 16:
			return (o + format(off, base).rjust(7, "0") + "\n").encode()


@kind
def xd(r):
	b = r.choice([r.randbytes(r.randint(0, 70)), r.randbytes(16) * r.randint(1, 4) + r.randbytes(9), b"\xff\x80\0a\n" * r.randint(1, 9)])
	fmts, o = [], []
	for _ in range(r.randint(0, 3)):
		if r.random() < .2:
			fmts.append((1, "c"))
			o.append("-c")
		else:
			w, st = r.randint(0, 3), r.choice("odx")
			fmts.append((1 << w, st))
			o.append("-" + r.choice(["1b", "2w", "4l", "8v"][w]) + st)
	base, swab, rep = r.choice("xxod"), r.random() < .2, r.random() < .3
	o += ["-a" + base] * (base != "x") + ["-s"] * swab + ["-r"] * rep + ["-u"] * (r.random() < .1)
	return Case("xd %s f" % " ".join(o), {"f": b}, want=xdump(b, fmts or [(4, "x")], base, swab, rep), ok=True)


@kind
def dd(r):
	k = r.random()
	if k < .12:		# numbers and words that are none
		a = r.choice(["-bs 0", "-bs -1", "-bs 2x", "-bs x2", "-bs 9999999999", "-ibs 4294967297", "-obs 65536x65536", "-bs 1z", "-count ''", "-bs 4194304k", "-count 99999999999999999999",
			"-conv lcase,upcase", "-conv x", "-bs", "-zz 1", "-iseek 9223372036854775807", "-count 18014398509481985k"])
		return Case("dd %s < f" % a, {"f": data(r)}, want=b"", ok=False)
	a, kw = [], {}
	for n in ("ibs", "obs", "bs", "cbs"):
		if r.random() < .4:
			kw[n] = v = r.choice(DDSIZES)
			a.append("-%s %s" % (n, r.choice([str(v), "1x%d" % v, "1b"]) if v == 512 else v))
	for n in ("skip", "iseek", "count"):
		if r.random() < .3:
			kw[n] = r.choice([0, 1, 2, 5, 40])
			a.append("-%s %d" % (n, kw[n]))
	conv = [c for c in ["lcase", "ucase", "swab", "sync", "noerror"] if r.random() < .2]
	how = r.choice([None, None, "block", "unblock", "ebcdic", "ibm"])
	back = ""
	if how in ("ebcdic", "ibm"):
		if how == "ibm" or "cbs" in kw:
			how = "block"
		else:
			back = " | dd -conv ascii >[2] /dev/null"
			conv = [c for c in conv if c != "swab"]
	if how:
		conv.append(how)
	r.shuffle(conv)
	if conv:
		a.append("-conv " + ",".join(conv))
	r.shuffle(a)
	ibs, obs = (kw["bs"],) * 2 if "bs" in kw else (kw.get("ibs", 512), kw.get("obs", 512))
	cbs = kw.get("cbs", 0)
	x = text(r, nl=30) if how or r.random() < .3 else data(r)

	def model(f):
		b = f["f"][(kw.get("skip", 0) + kw.get("iseek", 0)) * ibs:]
		recs = [b[i:i + ibs] for i in range(0, len(b), ibs)]
		if "count" in kw:
			recs = recs[:kw["count"]]
		if "sync" in conv:
			recs = [c.ljust(ibs, b"\0") for c in recs]
		if "swab" in conv:
			recs = [b"".join(c[i:i + 2][::-1] if i + 1 < len(c) else c[i:] for i in range(0, len(c), 2)) for c in recs]
		b = b"".join(recs)
		if "ucase" in conv:
			b = b.upper()
			if "lcase" in conv and how != "block" and how != "ebcdic":
				b = b.lower()
			elif "lcase" in conv:
				b = b.lower()
		elif "lcase" in conv:
			b = b.lower()
		if how == "block" and cbs:
			ls = b.split(b"\n")
			if ls[-1] == b"":
				ls.pop()
			b = b"".join(l[:cbs].ljust(cbs) for l in ls)
		elif how == "unblock" and cbs:
			b = b"".join(b[i:i + cbs].rstrip(b" ") + b"\n" for i in range(0, len(b), cbs))
		return b, True
	return Case("dd %s < f >[2] /dev/null%s" % (" ".join(a), back), {"f": x}, remake=model)


@kind
def look(r):
	o, t = r.choice(["", "x", "d", "f", "df", "xf", "xd"]), r.choice([None, None, "", ":"])

	def key(l):
		l = l.split("\t" if t is None else t)[0] if t != "" else l
		if "d" in o:
			l = "".join(c for c in l if c.isalnum() or c in " \t")
		return l.lower() if "f" in o else l
	ls = sorted(set("".join(r.choice("abAB1.:\t") for _ in range(r.randint(1, 5))) for _ in range(r.randint(1, 40))), key=lambda l: (key(l), l))
	k = r.choice(ls)[:r.randint(1, 3)]
	end = r.choice(ls)[:r.randint(1, 3)] if "x" not in o and r.random() < .3 else None
	if t != "":
		k = k.split(t or "\t")[0]
	if not key(k):
		return None

	def model(f):
		want = [l for l in splitlines(f["f"]) if (key(k) <= key(l) <= key(end) if end else key(l) == key(k) if "x" in o else key(l).startswith(key(k)))]
		return out(want), None if end else bool(want)
	fl = ["-" + o] * (o != "") + ["-r '%s'" % end] * (end is not None) + ["-t '%s'" % t] * (t is not None)
	r.shuffle(fl)
	return Case("look %s '%s' f" % (" ".join(fl), k), {"f": out(ls)}, remake=model)


@kind
def diff(r):
	a = few(r, 14)
	b = list(a)
	for _ in range(r.randint(0, 4)):
		i = r.randint(0, len(b))
		k = r.random()
		if k < .4:
			b[i:i] = few(r, 3)
		elif k < .7:
			del b[i:i + r.randint(1, 3)]
		else:
			b[i:i + 1] = few(r, 2)
	e = r.random() < .4

	def rng(s):
		p = [int(x) for x in s.split(",")]
		return p[0], p[-1]

	def check(res):
		import re
		o = res.out.decode()
		ls = o.split("\n")[:-1]
		if (o == "") != (a == b):
			return "a difference %s" % ("invented" if a == b else "missed")
		if bool(res.status) != (a != b):
			return "status %r" % res.status
		if e:
			t = list(a)
			while ls:
				m = re.fullmatch(r"([\d,]+)([acd])", ls.pop(0))
				if not m:
					return "not an ed command"
				x, y = rng(m[1])
				new = []
				if m[2] != "d":
					while ls and ls[0] != ".":
						new.append(ls.pop(0))
					if not ls:
						return "text without its ."
					ls.pop(0)
				if m[2] == "a":
					t[y:y] = new
				else:
					t[x - 1:y] = new
			return None if t == b else "the script does not make f2: %r" % t
		t, off = list(a), 0
		while ls:
			m = re.fullmatch(r"([\d,]+)([acd])([\d,]+)", ls.pop(0))
			if not m:
				return "not a change line"
			(x, y), (u, v) = rng(m[1]), rng(m[3])
			old, new = [], []
			if m[2] in "cd":
				for _ in range(y - x + 1):
					old.append(ls.pop(0))
			if m[2] == "c" and ls.pop(0) != "---":
				return "no ---"
			if m[2] in "ac":
				for _ in range(v - u + 1):
					new.append(ls.pop(0))
			if m[2] == "a":
				t[y + off:y + off] = [l[2:] for l in new]
			else:
				if [l[2:] for l in old] != a[x - 1:y]:
					return "the lines it takes out are not f1's"
				t[x - 1 + off:y + off] = [l[2:] for l in new]
			off += len(new) - len(old)
		return None if t == b else "the changes do not make f2: %r" % t
	return Case("diff %s f1 f2" % ("-e" if e else ""), {"f1": out(a), "f2": out(b)}, check=check)


@kind
def sed(r):
	import sedmodel
	return sedmodel.case(r)


@kind
def ed(r):
	import edmodel
	return edmodel.case(r)


@kind
def getline(r):
	"""getline(1): lines of any length, of one file and several"""
	fs = {n: b"".join((data(r, 60).replace(b"\n", b"") * r.choice([1, 1, 1, 40]))[:5000] + b"\n" for _ in range(r.randint(0, 5))) for n in ("f", "g")}
	for n in fs:
		if fs[n] and r.random() < .3:
			fs[n] = fs[n][:-1]
	l = {n: [x + b"\n" for x in fs[n].split(b"\n")[:-1]] + [x for x in fs[n].split(b"\n")[-1:] if x] for n in fs}
	names = [r.choice(["f", "g"]) for _ in range(r.randint(1, 3))]
	k = r.randrange(4)
	if k == 0:
		return Case("getline -m " + " ".join(names), fs, want=b"".join(fs[n] for n in names), ok=True)
	if k == 1:
		return Case("{getline /fd/0 > t; cat} < f; cat t", fs, want=b"".join(l["f"][1:] + l["f"][:1]), ok=True)
	n = r.randint(1, 6) if k == 2 else 1
	return Case("getline %s%s" % ("-n %d " % n if k == 2 else "", " ".join(names)), fs,
		want=b"".join(b"".join(l[x][:n if i == 0 else 1]) for i, x in enumerate(names)), ok=True)


@kind
def units(r):
	"""units(1): sums of units by its grammar, over a small file of them"""
	names = ["m", "kg", "sec"]
	defs = {"m": (1.0, (1, 0, 0)), "kg": (1.0, (0, 1, 0)), "sec": (1.0, (0, 0, 1))}
	db = "/ units\n\nm\t#\nkg\t#\nsec\t#\n"
	pre = {"kilo": 1e3, "milli": 1e-3, "μ": 1e-6, "": 1.0, "centi": 1e-2, "mega": 1e6}

	class Unlike(Exception):
		pass

	def num():
		s = r.choice(["%d" % r.randint(1, 99), "%.2f" % r.uniform(.01, 50), "%de%d" % (r.randint(1, 9), r.randint(-4, 4)), ".5", "3."])
		return s, float(s)

	def put(x, lev, d):
		"""(written, value, dimensions), fit for a place that takes level lev"""
		k = r.randint(0, 4) if d > 0 else 0
		if k == 0:
			if r.random() < .45:
				s, v = num()
				return s, v, (0, 0, 0)
			n, p = r.choice(names), r.choice(sorted(pre))
			v, dim = defs[n]
			s = p + n
			if len(n) > 1 and n != "sec" and r.random() < .2:
				s += "s"
			return s, v * pre[p] if p else v, dim
		if k == 4:
			s, v, a = put(x, 4, d - 1)
			t, w, b = put(x, 3, d - 1) if r.random() < .3 else (r.choice([str(r.randint(1, 9)), "1.5"]) + " (" + s + ")", 0, 0)
			if not b:
				w, b = v * float(t.split()[0]), a
			op = r.choice("+-")
			if a != b:
				raise Unlike("%s must be like units" % {"+": "add", "-": "sub"}[op])
			s, v, dim = s + op + "(" + t + ")", v + w if op == "+" else v - w, a
		elif k == 3:
			s, v, a = put(x, 3, d - 1)
			t, w, b = put(x, 2, d - 1)
			op = r.choice(["*", "/", " / ", "×", "÷"])
			if op.strip() in "*×":
				s, v, dim = s + op + t, v * w, tuple(i + j for i, j in zip(a, b))
			else:
				if w == 0:
					raise Skip()
				s, v, dim = s + op + t, v / w, tuple(i - j for i, j in zip(a, b))
		elif k == 2:
			s, v, a = put(x, 2, d - 1)
			t, w, b = put(x, 1, d - 1)
			s, v, dim = s + " " + t, v * w, tuple(i + j for i, j in zip(a, b))
		else:
			s, v, a = put(x, 0, d - 1)
			n = r.randint(0, 6)
			e = {1: "¹", 2: "²", 3: "³"}.get(n) if r.random() < .5 else None
			s, v, dim = s + (e or "^%d" % n), v ** n, tuple(i * n for i in a)
		if k > lev:
			s = "(" + s + ")"
		if not 1e-200 < abs(v) < 1e200:
			raise Skip()		# overflow, underflow, and sums that cancel
		return s, v, dim

	def show(v, dim):
		def one(l):
			return "".join(" " + n + ("" if d == 1 else {2: "²", 3: "³", 4: "⁴"}.get(d, "^%d" % d)) for n, d in l if d > 0)
		if "%.7g" % (v * (1 - 1e-12)) != "%.7g" % (v * (1 + 1e-12)):
			raise Skip()		# the last figure could be either
		t = "%.7g" % v + one(zip(["m", "kg", "sec"], dim))
		return t + (" /" + one(zip(["m", "kg", "sec"], [-d for d in dim])) if min(dim) < 0 else "")

	try:
		for n in r.sample(["ell", "stone", "hour", "acre", "knot"], r.randint(1, 5)):
			s, v, dim = put(0, 4, 2)
			if s[0] in "/:#":
				continue
			db += n + "\t" + s + "\n"
			defs[n] = v, dim
			names.append(n)
	except (Unlike, Skip, OverflowError):
		return None
	out, inp, have = "you have: ", "", None
	for _ in range(r.randint(1, 8)):
		try:
			s, v, dim = put(0, 4, 3)
		except (Skip, OverflowError):
			return None
		except Unlike:
			continue
		inp += s + "\n"
		if have is None:
			have = v, dim
			out += "you want: "
			continue
		u, a = have
		try:
			out += "\t* %s\n\t/ %s\n" % (show(u / v, tuple(i - j for i, j in zip(a, dim))), show(v / u, tuple(j - i for i, j in zip(a, dim))))
		except Skip:
			return None
		out += "you have: "
		have = None
	if r.random() < .2:
		inp = inp[:-1]
	return Case("units db", {"db": db.encode(), "in": inp.encode()}, want=(out + "\n").encode(), ok=True)


@kind
def small(r):
	"""zeros(1), xargs(1) and date(1)"""
	k = r.randrange(4)
	if k == 0:
		bs, n, v = r.choice([1, 7, 512, 8192, 10000]), r.randint(1, 5), r.randrange(256)
		f = " -v %x" % v if r.random() < .7 else ""
		return Case("zeros%s %d %d" % (f, bs, n), want=bytes([v if f else 0]) * (bs * n), ok=True)
	if k == 1:
		ls = [[word(r, 5, .1, .1) for _ in range(r.randint(0, 4))] for _ in range(r.randint(0, 6))]
		return Case("xargs echo %s < in" % "a b", {"in": out([r.choice([" ", "\t", "  "]).join(l) for l in ls])},
			want=out(["a b " + " ".join(l) for l in ls if l]), ok=True)
	if k == 2:
		bad = r.choice(["zeros 1x", "zeros 5 -- -1", "zeros -v xyz 1", "date -u 99999999999", "date -u ''", "sleep 1x", "getline nofile", "xargs nocmd < /dev/null",
			"time nocmd", "zeros 10 >[1=0] < in", "getline in >[1=0] < in", "stream nofile"])
		return Case("load std; if {%s} {echo yes} {echo no}" % bad, {"in": b"x\n"}, want=b"no\n")
	import time
	t = r.choice([r.randrange(1 << 31), 0, (1 << 31) - 1, r.randrange(1 << 20)])
	if r.random() < .3:
		return Case("date -n %d" % t, want=b"%d\n" % t, ok=True)
	return Case("date -u %d" % t, want=time.strftime("%a %b %d %H:%M:%S GMT %Y\n", time.gmtime(t)).encode(), ok=True)


@kind
def calc(r):
	import calcmodel
	return calcmodel.case(r)
